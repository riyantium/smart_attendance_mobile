from datetime import date, datetime, time, timedelta, timezone
from zoneinfo import ZoneInfo
from uuid import uuid4
import csv
import io

from fastapi import APIRouter, Depends, HTTPException, Body, Query
from fastapi.responses import StreamingResponse
from pydantic import TypeAdapter, ValidationError
from sqlalchemy import select, func, and_, cast, String, text
from sqlalchemy.exc import IntegrityError

from . import academics as a
from . import academic_service as svc
from .attendance_register import register_data, render_register
from .models import User, AttendanceSession, AuditLog, FallbackCode
from .security import random_id

MANAGED = {k: v for k, v in a.academic_tables.items() if k not in {"lectures", "corrections"}}

def parse(table, values, partial=False):
    allowed = {c.name: c for c in table.c if c.name != "id"}
    if not isinstance(values, dict) or set(values) - set(allowed):
        svc.fail("Unknown fields")
    result = {}
    for key, value in values.items():
        col = allowed[key]
        if value is None and col.nullable:
            result[key] = None
            continue
        try:
            result[key] = TypeAdapter(col.type.python_type).validate_python(value)
        except (ValidationError, NotImplementedError):
            svc.fail("Invalid " + key)
    if not partial:
        for col in allowed.values():
            if col.name not in result and not col.nullable and col.default is None:
                svc.fail("Missing " + col.name)
    return result

def validate(db, kind, data, current=None):
    merged = dict(current or {}) | data
    if merged.get("starts_on") and merged.get("ends_on") and merged["starts_on"] > merged["ends_on"]:
        svc.fail("End date precedes start date")
    if kind == "years" and merged["starts_on"] == merged["ends_on"]:
        svc.fail("Academic year must span more than one day")
    if kind == "semesters" and (merged["number"] < 1 or merged["study_year"] < 1):
        svc.fail("Study year and semester must be positive")
    if kind == "subjects" and merged["classification"] not in {"theory", "practical", "tutorial"}:
        svc.fail("Invalid subject classification")
    if kind in {"students", "faculty"}:
        user = db.get(User, merged["user_id"])
        if not user or user.role != ("student" if kind == "students" else "faculty"):
            svc.fail("Account role does not match profile")
    if kind == "offerings":
        division = svc.row(db, a.divisions, merged["division_id"])
        semester = svc.row(db, a.semesters, division["semester_id"])
        subject = svc.row(db, a.subjects, merged["subject_id"])
        if semester["program_id"] != subject["program_id"]:
            svc.fail("Subject and division must belong to the same program")
        if merged.get("batch_id") and svc.row(db, a.batches, merged["batch_id"])["division_id"] != merged["division_id"]:
            svc.fail("Batch does not belong to division")
        c = a.offerings.c
        duplicate = select(c.id).where(c.subject_id == merged["subject_id"], c.division_id == merged["division_id"],
            c.batch_id == merged.get("batch_id") if merged.get("batch_id") else c.batch_id.is_(None))
        if current:
            duplicate = duplicate.where(c.id != current["id"])
        if db.scalar(duplicate):
            svc.fail("Offering already exists for this class", 409)
    if kind == "class_enrollments" and merged.get("batch_id"):
        if svc.row(db, a.batches, merged["batch_id"])["division_id"] != merged["division_id"]:
            svc.fail("Batch does not belong to division")
    if kind == "enrollments":
        offering = svc.row(db, a.offerings, merged["offering_id"])
        c = a.class_enrollments.c
        q = select(c.id).where(c.student_id == merged["student_id"], c.division_id == offering["division_id"],
            c.active.is_(True), c.starts_on <= merged["starts_on"],
            c.ends_on.is_(None) | (c.ends_on >= merged["starts_on"]))
        if offering["batch_id"]:
            q = q.where(c.batch_id == offering["batch_id"])
        if not db.scalar(q):
            svc.fail("Student needs an effective class and batch enrollment first")
    if kind in {"class_enrollments", "enrollments", "assignments"}:
        table = a.academic_tables[kind]
        c = table.c
        overlap = select(c.id).where(c.active.is_(True), c.starts_on <= (merged.get("ends_on") or date.max),
            c.ends_on.is_(None) | (c.ends_on >= merged["starts_on"]))
        if kind == "class_enrollments":
            overlap = overlap.where(c.division_id == merged["division_id"],
                (c.student_id == merged["student_id"]) | (c.roll_number == merged["roll_number"]))
        elif kind == "enrollments":
            overlap = overlap.where(c.offering_id == merged["offering_id"], c.student_id == merged["student_id"])
        else:
            overlap = overlap.where(c.offering_id == merged["offering_id"], c.faculty_id == merged["faculty_id"])
        if current:
            overlap = overlap.where(c.id != current["id"])
        if merged.get("active", True) and db.scalar(overlap):
            svc.fail("Effective dates overlap an existing relationship", 409)
    if kind == "timetables":
        if merged["starts_at"] >= merged["ends_at"]:
            svc.fail("End time must follow start time")
        if (merged.get("weekday") is None) == (merged.get("one_date") is None):
            svc.fail("Specify weekday or one_date")
        if merged.get("weekday") is not None and not 0 <= merged["weekday"] <= 6:
            svc.fail("Weekday must be 0–6")
        if merged.get("one_date") and not merged["starts_on"] <= merged["one_date"] <= merged["ends_on"]:
            svc.fail("One-time date is outside the effective range")
        if not svc.assigned(db, merged["offering_id"], merged["faculty_id"], merged["starts_on"]):
            svc.fail("Faculty is not assigned to this offering")
        offering = svc.row(db, a.offerings, merged["offering_id"])
        c = a.timetables.c
        rows = db.execute(select(a.timetables).where(c.active.is_(True),
            c.starts_on <= merged["ends_on"], c.ends_on >= merged["starts_on"],
            c.starts_at < merged["ends_at"], c.ends_at > merged["starts_at"])).mappings()
        for other in rows:
            if current and other["id"] == current["id"]:
                continue
            overlap = (merged.get("one_date") == other["one_date"] if merged.get("one_date") and other["one_date"]
                else (merged["one_date"].weekday() == other["weekday"] if merged.get("one_date")
                else other["one_date"].weekday() == merged["weekday"] if other["one_date"]
                else merged["weekday"] == other["weekday"]))
            other_offer = svc.row(db, a.offerings, other["offering_id"])
            if overlap and (other["faculty_id"] == merged["faculty_id"] or other["room"].casefold() == merged["room"].casefold()
                            or other_offer["division_id"] == offering["division_id"]):
                svc.fail("Timetable overlaps faculty, room or class", 409)

def schedule_lock(db):
    if db.get_bind().dialect.name == "postgresql":
        db.execute(text("SELECT pg_advisory_xact_lock(648203917)"))

def check_lecture_overlap(db, offering_id, faculty_id, start, end, room=None, exclude=None):
    offering = svc.row(db, a.offerings, offering_id)
    l, o, t = a.lectures.c, a.offerings.c, a.timetables.c
    q = select(l.id, l.faculty_id, o.division_id, o.batch_id, t.room).select_from(
        a.lectures.join(a.offerings, o.id == l.offering_id).outerjoin(a.timetables, t.id == l.timetable_id)
    ).where(l.state != "CANCELLED", l.starts_at < end, l.ends_at > start)
    if exclude:
        q = q.where(l.id != exclude)
    for other in db.execute(q).mappings():
        same_class = other["division_id"] == offering["division_id"] and (
            not other["batch_id"] or not offering["batch_id"] or other["batch_id"] == offering["batch_id"])
        if same_class or other["faculty_id"] == faculty_id or (room and other["room"] and room.casefold() == other["room"].casefold()):
            svc.fail("Lecture overlaps faculty, room or class", 409)

def router(db_dependency, require_roles, audit, settings):
    r = APIRouter(prefix="/academics", tags=["academics"])
    admin = require_roles("admin")
    authenticated = require_roles("student", "faculty", "admin")
    faculty_role = require_roles("faculty", "admin")

    def table_for(kind):
        if kind not in MANAGED:
            svc.fail("Unknown academic entity", 404)
        return MANAGED[kind]

    @r.get("/manage-schema")
    def manage_schema(user=Depends(admin)):
        return {kind: [{"name": col.name, "type": col.type.python_type.__name__,
                         "required": not col.nullable and col.default is None,
                         "reference": next((fk.column.table.name.removeprefix("academic_")
                                            for fk in col.foreign_keys), None)}
                        for col in table.c if col.name != "id"] for kind, table in MANAGED.items()}

    @r.get("/manage/{kind}")
    def list_entities(kind: str, search: str = "", active: bool | None = None,
                      limit: int = Query(50, ge=1, le=100), offset: int = Query(0, ge=0),
                      user=Depends(admin), db=Depends(db_dependency)):
        table = table_for(kind)
        q = select(table)
        if active is not None:
            q = q.where(table.c.active == active)
        if search and "name" in table.c:
            q = q.where(table.c.name.icontains(search, autoescape=True))
        return [dict(x) for x in db.execute(q.order_by(table.c.id).limit(limit).offset(offset)).mappings()]

    @r.post("/manage/{kind}", status_code=201)
    def create_entity(kind: str, values: dict = Body(...), user=Depends(admin), db=Depends(db_dependency)):
        table = table_for(kind)
        data = parse(table, values)
        try:
            if kind in {"timetables", "offerings", "class_enrollments", "enrollments", "assignments"}:
                schedule_lock(db)
            validate(db, kind, data)
            id = uuid4().hex
            db.execute(table.insert().values(id=id, **data))
            audit(db, user.id, "ACADEMIC_CREATE", id, kind)
            db.commit()
            return dict(svc.row(db, table, id))
        except IntegrityError:
            db.rollback()
            svc.fail("Invalid reference or duplicate entity", 409)

    @r.patch("/manage/{kind}/{id}")
    def update_entity(kind: str, id: str, values: dict = Body(...), user=Depends(admin), db=Depends(db_dependency)):
        table = table_for(kind)
        current = svc.row(db, table, id)
        data = parse(table, values, True)
        # Historical relationships are replaced with a new effective-dated row.
        if kind in {"enrollments", "class_enrollments", "assignments"} and set(data) - {"active", "ends_on"}:
            svc.fail("Create a new effective-dated relationship")
        immutable = {c.name for c in table.c if c.foreign_keys}
        if any(key in data and data[key] != current[key] for key in immutable):
            svc.fail("Academic relationships cannot be reassigned; create a new entity")
        if kind in {"students", "faculty"} and "user_id" in data:
            svc.fail("Account association cannot be changed")
        try:
            if kind in {"timetables", "offerings", "class_enrollments", "enrollments", "assignments"}:
                schedule_lock(db)
            validate(db, kind, data, current)
            db.execute(table.update().where(table.c.id == id).values(**data))
            audit(db, user.id, "ACADEMIC_UPDATE", id, kind)
            db.commit()
            return dict(svc.row(db, table, id))
        except IntegrityError:
            db.rollback()
            svc.fail("Invalid reference or duplicate entity", 409)

    @r.post("/lectures")
    def plan_lecture(values: dict = Body(...), user=Depends(faculty_role), db=Depends(db_dependency)):
        try:
            schedule_lock(db)
            offering_id = values["offering_id"]
            day = date.fromisoformat(values["local_date"])
            faculty = values["faculty_id"] if user.role == "admin" else svc.faculty_id(db, user)
            timetable_id = values.get("timetable_id")
            reason = values.get("reason")
            if not svc.assigned(db, offering_id, faculty, day):
                svc.fail("Faculty is not assigned", 403)
            svc.row(db, a.offerings, offering_id)
            if timetable_id:
                t = svc.row(db, a.timetables, timetable_id)
                if not t["active"] or t["offering_id"] != offering_id or t["faculty_id"] != faculty or not t["starts_on"] <= day <= t["ends_on"] or (
                    t["one_date"] != day if t["one_date"] else t["weekday"] != day.weekday()):
                    svc.fail("Timetable does not match lecture")
                start = t["starts_at"]
                end = t["ends_at"]
                room = t["room"]
            else:
                if not reason or not str(reason).strip():
                    svc.fail("Unscheduled lectures require a reason")
                start = time.fromisoformat(values["start_time"])
                end = time.fromisoformat(values["end_time"]) if values.get("end_time") else (
                    datetime.combine(day, start) + timedelta(hours=1)).time()
                room = None
            if end <= start:
                svc.fail("Lecture end must follow start")
            instant = datetime.combine(day, start, ZoneInfo(settings.institution_timezone)).astimezone(timezone.utc).replace(tzinfo=None)
            finish = datetime.combine(day, end, ZoneInfo(settings.institution_timezone)).astimezone(timezone.utc).replace(tzinfo=None)
            check_lecture_overlap(db, offering_id, faculty, instant, finish, room)
            id = uuid4().hex
            db.execute(a.lectures.insert().values(id=id, offering_id=offering_id, faculty_id=faculty,
                timetable_id=timetable_id, local_date=day, starts_at=instant, ends_at=finish, state="PLANNED", reason=reason))
            audit(db, user.id, "LECTURE_PLANNED", id, "OK")
            db.commit()
            return {"id": id}
        except (KeyError, ValueError, IntegrityError):
            db.rollback()
            svc.fail("Invalid or duplicate lecture", 409)

    @r.post("/lectures/{id}/cancel")
    def cancel(id: str, values: dict = Body(...), user=Depends(faculty_role), db=Depends(db_dependency)):
        lecture = svc.row(db, a.lectures, id)
        svc.authorize_lecture(db, lecture, user)
        if not values.get("reason") or lecture["state"] != "PLANNED":
            svc.fail("Only planned lectures can be cancelled with a reason", 409)
        claimed = db.execute(a.lectures.update().where(a.lectures.c.id == id,
            a.lectures.c.state == "PLANNED").values(state="CANCELLED", reason=str(values["reason"])[:1000])).rowcount
        if claimed != 1:
            svc.fail("Lecture state changed", 409)
        audit(db, user.id, "LECTURE_CANCELLED", id, "OK")
        db.commit()
        return {"state": "CANCELLED"}

    @r.post("/lectures/{id}/reschedule")
    def reschedule(id: str, values: dict = Body(...), user=Depends(faculty_role), db=Depends(db_dependency)):
        lecture = svc.row(db, a.lectures, id)
        svc.authorize_lecture(db, lecture, user)
        if lecture["state"] != "PLANNED" or not values.get("reason"):
            svc.fail("Only planned lectures can be rescheduled with a reason", 409)
        try:
            schedule_lock(db)
            instant = datetime.fromisoformat(values["starts_at"].replace("Z", "+00:00"))
            if instant.tzinfo is None:
                svc.fail("Timezone offset required")
            day = instant.astimezone(ZoneInfo(settings.institution_timezone)).date()
            if not svc.assigned(db, lecture["offering_id"], lecture["faculty_id"], day):
                svc.fail("Faculty is not assigned on that date", 403)
            start = instant.astimezone(timezone.utc).replace(tzinfo=None)
            finish = start + (lecture["ends_at"] - lecture["starts_at"])
            room = svc.row(db, a.timetables, lecture["timetable_id"])["room"] if lecture["timetable_id"] else None
            check_lecture_overlap(db, lecture["offering_id"], lecture["faculty_id"], start, finish, room, id)
            claimed = db.execute(a.lectures.update().where(a.lectures.c.id == id,
                a.lectures.c.state == "PLANNED").values(local_date=day,
                starts_at=start, ends_at=finish, reason=str(values["reason"])[:1000])).rowcount
            if claimed != 1:
                svc.fail("Lecture state changed", 409)
            audit(db, user.id, "LECTURE_RESCHEDULED", id, "OK")
            db.commit()
        except (KeyError, ValueError, IntegrityError):
            db.rollback()
            svc.fail("Invalid reschedule", 409)
        return {"state": "PLANNED"}

    @r.post("/lectures/{id}/start")
    def start(id: str, user=Depends(faculty_role), db=Depends(db_dependency)):
        lecture = svc.row(db, a.lectures, id)
        svc.authorize_lecture(db, lecture, user)
        if lecture["state"] != "PLANNED" or lecture["local_date"] != svc.local_day(settings):
            svc.fail("Lecture is not available today", 409)
        # Conditional claim prevents two requests creating sessions for one lecture.
        claimed = db.execute(a.lectures.update().where(a.lectures.c.id == id,
            a.lectures.c.state == "PLANNED").values(state="CONDUCTING")).rowcount
        if claimed != 1:
            db.rollback()
            svc.fail("Lecture already started", 409)
        now = datetime.now(timezone.utc).replace(tzinfo=None)
        faculty_user = db.scalar(select(a.faculty.c.user_id).where(a.faculty.c.id == lecture["faculty_id"]))
        session = AttendanceSession(id=random_id("sess"), subject=svc.row(db, a.subjects,
            svc.row(db, a.offerings, lecture["offering_id"])["subject_id"])["name"],
            faculty_id=faculty_user, nonce=random_id("nonce"), ble_id=str(uuid4()), opened_at=now,
            expires_at=now + timedelta(seconds=settings.session_ttl_seconds))
        db.add(session)
        db.flush()
        db.execute(a.lectures.update().where(a.lectures.c.id == id).values(session_id=session.id))
        e = a.enrollments.c
        c = a.class_enrollments.c
        offering = svc.row(db, a.offerings, lecture["offering_id"])
        membership = select(c.id).where(c.student_id == e.student_id, c.division_id == offering["division_id"],
            c.active.is_(True), c.starts_on <= lecture["local_date"],
            c.ends_on.is_(None) | (c.ends_on >= lecture["local_date"]))
        if offering["batch_id"]:
            membership = membership.where(c.batch_id == offering["batch_id"])
        students = select(e.student_id).join(a.students, a.students.c.id == e.student_id).where(
            e.offering_id == lecture["offering_id"], e.active.is_(True), a.students.c.active.is_(True),
            e.starts_on <= lecture["local_date"], e.ends_on.is_(None) | (e.ends_on >= lecture["local_date"]),
            membership.correlate(a.enrollments).exists()).distinct()
        for student in db.scalars(students):
            db.execute(a.eligibility.insert().values(lecture_id=id, student_id=student))
        audit(db, user.id, "ACADEMIC_SESSION_STARTED", id, "OK")
        db.commit()
        return {"session_id": session.id, "subject": session.subject, "ble_id": session.ble_id,
                "opened_at": int(now.replace(tzinfo=timezone.utc).timestamp()),
                "expires_at": int(session.expires_at.replace(tzinfo=timezone.utc).timestamp())}

    @r.post("/lectures/{id}/finalize")
    def finalize(id: str, user=Depends(faculty_role), db=Depends(db_dependency)):
        lecture = svc.row(db, a.lectures, id)
        svc.authorize_lecture(db, lecture, user)
        if lecture["state"] != "CONDUCTING" or not lecture["session_id"]:
            svc.fail("Lecture is not conducting", 409)
        session = db.get(AttendanceSession, lecture["session_id"])
        session.closed_at = datetime.now(timezone.utc).replace(tzinfo=None)
        db.execute(FallbackCode.__table__.update()
            .where(FallbackCode.session_id == session.id)
            .where(FallbackCode.status.in_(["ACTIVE", "PENDING_INSPECTION"]))
            .values(status="CANCELLED"))
        svc.finalize_session(db, session.id)
        audit(db, user.id, "LECTURE_FINALIZED", id, "OK")
        db.commit()
        return {"state": "FINALIZED"}

    @r.post("/lectures/{id}/corrections")
    def correct(id: str, values: dict = Body(...), user=Depends(faculty_role), db=Depends(db_dependency)):
        lecture = svc.row(db, a.lectures, id)
        svc.authorize_lecture(db, lecture, user)
        student = values.get("student_id")
        if lecture["state"] != "FINALIZED" or values.get("decision") not in {"PRESENT", "ABSENT"} or not str(values.get("reason", "")).strip():
            svc.fail("Finalized lecture, decision and reason required")
        if not db.scalar(select(a.eligibility.c.student_id).where(a.eligibility.c.lecture_id == id,
                                                                   a.eligibility.c.student_id == student)):
            svc.fail("Student was not eligible", 403)
        db.execute(a.corrections.insert().values(id=uuid4().hex, lecture_id=id, student_id=student,
            actor_id=user.id, decision=values["decision"], reason=str(values["reason"])[:1000],
            created_at=datetime.now(timezone.utc).replace(tzinfo=None)))
        audit(db, user.id, "ATTENDANCE_CORRECTION", id, values["decision"])
        db.commit()
        return {"status": "RECORDED"}

    def filters(year_id: str | None = None, semester_id: str | None = None,
                department_id: str | None = None, division_id: str | None = None,
                batch_id: str | None = None, offering_id: str | None = None,
                student_id: str | None = None, from_date: date | None = None,
                to_date: date | None = None, lecture_id: str | None = None,
                student_search: str | None = Query(None, max_length=100)):
        if from_date and to_date and from_date > to_date:
            svc.fail("Invalid date range")
        return locals()

    @r.get("/profile")
    def profile(user=Depends(authenticated), db=Depends(db_dependency)):
        if user.role == "student":
            sid = svc.student_id(db, user)
            return {**dict(svc.row(db, a.students, sid)), "enrollments": [dict(x) for x in db.execute(
                select(a.enrollments, a.subjects.c.name.label("subject")).select_from(
                    a.enrollments.join(a.offerings, a.offerings.c.id == a.enrollments.c.offering_id)
                    .join(a.subjects, a.subjects.c.id == a.offerings.c.subject_id)
                ).where(a.enrollments.c.student_id == sid).order_by(a.enrollments.c.starts_on)
            ).mappings()]}
        if user.role == "faculty":
            return dict(svc.row(db, a.faculty, svc.faculty_id(db, user)))
        return {"role": "admin"}

    @r.get("/offerings")
    def offerings(user=Depends(authenticated), db=Depends(db_dependency)):
        q = select(a.offerings, a.subjects.c.name.label("subject")).join(
            a.subjects, a.subjects.c.id == a.offerings.c.subject_id).where(a.offerings.c.active.is_(True))
        if user.role == "faculty":
            q = q.where(select(a.assignments.c.id).where(a.assignments.c.offering_id == a.offerings.c.id,
                a.assignments.c.faculty_id == svc.faculty_id(db, user), a.assignments.c.active.is_(True),
                a.assignments.c.ends_on.is_(None) | (a.assignments.c.ends_on >= svc.local_day(settings))).exists())
        elif user.role == "student":
            q = q.where(select(a.enrollments.c.id).where(a.enrollments.c.offering_id == a.offerings.c.id,
                a.enrollments.c.student_id == svc.student_id(db, user), a.enrollments.c.active.is_(True),
                a.enrollments.c.ends_on.is_(None) | (a.enrollments.c.ends_on >= svc.local_day(settings))).exists())
        return [dict(x) for x in db.execute(q.order_by(a.offerings.c.id).limit(500)).mappings()]

    @r.get("/timetable")
    def timetable(f=Depends(filters), user=Depends(authenticated), db=Depends(db_dependency)):
        day = svc.local_day(settings)
        start, end = f["from_date"] or day, f["to_date"] or day + timedelta(days=7)
        if (end - start).days > 31 or end < start:
            svc.fail("Timetable range must be at most 31 days")
        l = a.lectures.c
        q = select(a.lectures, a.subjects.c.name.label("subject"), a.offerings.c.division_id,
                   a.offerings.c.batch_id).select_from(a.lectures.join(a.offerings,
                   l.offering_id == a.offerings.c.id).join(a.subjects, a.subjects.c.id == a.offerings.c.subject_id)
                   .join(a.divisions, a.divisions.c.id == a.offerings.c.division_id)
                   .join(a.semesters, a.semesters.c.id == a.divisions.c.semester_id)
                   .join(a.programs, a.programs.c.id == a.semesters.c.program_id)
                   ).where(l.local_date >= start, l.local_date <= end)
        if user.role == "faculty":
            q = q.where(l.faculty_id == svc.faculty_id(db, user))
        elif user.role == "student":
            sid = svc.student_id(db, user)
            q = q.where(select(a.enrollments.c.id).where(a.enrollments.c.student_id == sid,
                a.enrollments.c.offering_id == l.offering_id, a.enrollments.c.active.is_(True),
                a.enrollments.c.starts_on <= l.local_date,
                a.enrollments.c.ends_on.is_(None) | (a.enrollments.c.ends_on >= l.local_date)).exists())
        for key, col in (("offering_id", l.offering_id), ("division_id", a.offerings.c.division_id),
                         ("batch_id", a.offerings.c.batch_id), ("year_id", a.semesters.c.year_id),
                         ("semester_id", a.semesters.c.id), ("department_id", a.programs.c.department_id)):
            if f[key]:
                q = q.where(col == f[key])
        result = [dict(row) for row in db.execute(q.order_by(l.local_date, l.starts_at, l.id).limit(500)).mappings()]
        existing = {(r["timetable_id"], r["local_date"]) for r in result}
        t = a.timetables.c
        schedules = select(a.timetables, a.subjects.c.name.label("subject"), a.offerings.c.division_id,
            a.offerings.c.batch_id).select_from(a.timetables.join(a.offerings, t.offering_id == a.offerings.c.id)
            .join(a.subjects, a.subjects.c.id == a.offerings.c.subject_id)
            .join(a.divisions, a.divisions.c.id == a.offerings.c.division_id)
            .join(a.semesters, a.semesters.c.id == a.divisions.c.semester_id)
            .join(a.programs, a.programs.c.id == a.semesters.c.program_id)
        ).where(t.active.is_(True), t.starts_on <= end, t.ends_on >= start)
        if user.role == "faculty":
            schedules = schedules.where(t.faculty_id == svc.faculty_id(db, user))
        elif user.role == "student":
            sid = svc.student_id(db, user)
            schedules = schedules.where(select(a.enrollments.c.id).where(a.enrollments.c.student_id == sid,
                a.enrollments.c.offering_id == t.offering_id, a.enrollments.c.active.is_(True),
                a.enrollments.c.starts_on <= end, a.enrollments.c.ends_on.is_(None) |
                (a.enrollments.c.ends_on >= start)).exists())
        for key, col in (("offering_id", t.offering_id), ("division_id", a.offerings.c.division_id),
                         ("batch_id", a.offerings.c.batch_id), ("year_id", a.semesters.c.year_id),
                         ("semester_id", a.semesters.c.id), ("department_id", a.programs.c.department_id)):
            if f[key]:
                schedules = schedules.where(col == f[key])
        for schedule in db.execute(schedules.limit(500)).mappings():
            for i in range((end - start).days + 1):
                day = start + timedelta(days=i)
                if not schedule["starts_on"] <= day <= schedule["ends_on"] or (schedule["id"], day) in existing:
                    continue
                if (schedule["one_date"] != day if schedule["one_date"] else schedule["weekday"] != day.weekday()):
                    continue
                result.append({"id": None, "timetable_id": schedule["id"], "offering_id": schedule["offering_id"],
                    "local_date": day, "subject": schedule["subject"], "state": "SCHEDULED",
                    "starts_at": str(schedule["starts_at"])})
        return sorted(result, key=lambda x: (str(x["local_date"]), str(x["starts_at"])))[:500]

    @r.post("/timetables/{id}/prepare")
    def prepare(id: str, values: dict = Body(...), user=Depends(faculty_role), db=Depends(db_dependency)):
        schedule = svc.row(db, a.timetables, id)
        return plan_lecture({"offering_id": schedule["offering_id"], "faculty_id": schedule["faculty_id"],
            "local_date": values.get("local_date"), "timetable_id": id}, user, db)

    def report_rows(db, f, user, report_type):
        types = {"student", "subject", "lecture", "division", "batch", "shortage", "monthly", "semester"}
        if report_type not in types:
            svc.fail("Unknown report type")
        q = svc.opportunities(db, f, user).subquery()
        student = [q.c.student_id, q.c.user_id, q.c.student_name, q.c.prn, q.c.roll_number]
        subject = [q.c.offering_id, q.c.subject, q.c.classification]
        keys = {
            "student": student + subject,
            "subject": subject,
            "lecture": student + subject + [q.c.lecture_id, q.c.local_date],
            "division": [q.c.division_id] + subject,
            "batch": [q.c.batch_id, q.c.division_id] + subject,
            "shortage": student,
            "monthly": [func.substr(cast(q.c.local_date, String), 1, 7).label("month")] + subject,
            "semester": [q.c.semester_id, q.c.year_id] + subject,
        }[report_type]
        query = select(*keys, func.count().label("total"), func.sum(q.c.present).label("present")).group_by(*keys)
        query = query.order_by(*keys)
        return query

    def format_row(row):
        result = dict(row)
        result["absent"] = result["total"] - result["present"]
        result["percentage"] = round(100 * result["present"] / result["total"], 2) if result["total"] else None
        result["threshold"] = settings.attendance_threshold
        result["status"] = "N/A" if result["percentage"] is None else (
            "SHORTAGE" if result["percentage"] < settings.attendance_threshold else "OK")
        return result

    @r.get("/reports/{report_type}")
    def report(report_type: str, f=Depends(filters), limit: int = Query(50, ge=1, le=100),
               offset: int = Query(0, ge=0), user=Depends(authenticated), db=Depends(db_dependency)):
        query = report_rows(db, f, user, report_type)
        sub = query.subquery()
        if report_type == "shortage":
            query = select(sub).where(sub.c.present * 100 < sub.c.total * settings.attendance_threshold).order_by(sub.c.student_id)
        rows = db.execute(query.limit(limit).offset(offset)).mappings()
        return {"rows": [format_row(row) for row in rows], "limit": limit, "offset": offset}

    @r.get("/analytics")
    def analytics(f=Depends(filters), user=Depends(authenticated), db=Depends(db_dependency)):
        q = svc.opportunities(db, f, user).subquery()
        total, present = db.execute(select(func.count(), func.coalesce(func.sum(q.c.present), 0)).select_from(q)).one()
        trend = db.execute(select(q.c.local_date, func.count(), func.sum(q.c.present)).group_by(
            q.c.local_date).order_by(q.c.local_date.desc()).limit(366)).all()
        subjects = db.execute(select(q.c.offering_id, q.c.subject, q.c.classification, func.count(),
            func.sum(q.c.present)).group_by(q.c.offering_id, q.c.subject, q.c.classification)
            .order_by(q.c.offering_id).limit(500)).all()
        # Aggregate each period independently so long histories are not truncated
        # by the daily chart's 366-date display limit.
        dialect = db.get_bind().dialect.name
        week = (func.date_trunc("week", q.c.local_date) if dialect == "postgresql" else
                func.date(q.c.local_date, "weekday 0", "-6 days"))
        month = func.substr(cast(q.c.local_date, String), 1, 7)
        weeks = db.execute(select(week, func.count(), func.sum(q.c.present)).group_by(week)
                           .order_by(week.desc()).limit(104)).all()
        months = db.execute(select(month, func.count(), func.sum(q.c.present)).group_by(month)
                            .order_by(month.desc()).limit(120)).all()
        overview = {}
        if user.role == "admin":
            for name, table in (("students", a.students), ("faculty", a.faculty), ("departments", a.departments),
                                ("divisions", a.divisions), ("offerings", a.offerings)):
                overview[name] = db.scalar(select(func.count()).select_from(table).where(table.c.active.is_(True)))
        return {"total": total, "present": present, "absent": total - present, "overview": overview,
                "percentage": round(present * 100 / total, 2) if total else None,
                "threshold": settings.attendance_threshold,
                "planning": svc.planning(present, total, settings.attendance_threshold),
                "conducted_lectures": db.scalar(select(func.count(func.distinct(q.c.lecture_id)))),
                "weekly": [{"period": str(k)[:10], "total": n, "present": p} for k, n, p in reversed(weeks)],
                "monthly": [{"period": k, "total": n, "present": p} for k, n, p in reversed(months)],
                "daily": [{"date": d, "total": n, "present": p} for d, n, p in trend],
                "subjects": [{"offering_id": i, "subject": s, "classification": c, "total": n,
                              "present": p} for i, s, c, n, p in subjects]}

    def safe_cell(value):
        if isinstance(value, str) and value.lstrip().startswith(("=", "+", "-", "@", "\t", "\r", "\n")):
            return "'" + value
        return value

    @r.get("/exports/{report_type}")
    def export(report_type: str, format: str = "xlsx", f=Depends(filters),
               user=Depends(authenticated), db=Depends(db_dependency)):
        if format not in {"xlsx", "csv"}:
            svc.fail("Use xlsx or csv")
        if report_type in {"student", "subject", "lecture", "division", "batch"}:
            lectures, students = register_data(db, f, user, settings)
            output = render_register(lectures, students, f, format)
            audit(db, user.id, "ACADEMIC_EXPORT", report_type, format)
            db.commit()
            return StreamingResponse(output, media_type=("text/csv" if format == "csv" else
                "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"), headers={
                "Content-Disposition": f'attachment; filename="attendance-register.{format}"',
                "Cache-Control": "no-store"})
        query = report_rows(db, f, user, report_type)
        if report_type == "shortage":
            sub = query.subquery()
            query = select(sub).where(sub.c.present * 100 < sub.c.total * settings.attendance_threshold).order_by(sub.c.student_id)
        rows = db.execute(query.limit(5001)).mappings().all()
        if len(rows) > 5000:
            svc.fail("Export exceeds 5000 rows. Narrow your filters.", 413)
        columns = list(query.selected_columns.keys()) + ["absent", "percentage", "threshold", "status"]
        formatted = [format_row(row) for row in rows]
        output = io.BytesIO()
        if format == "csv":
            buffer = io.StringIO()
            writer = csv.writer(buffer)
            writer.writerow(columns)
            writer.writerows([safe_cell(row.get(c)) for c in columns] for row in formatted)
            output.write(buffer.getvalue().encode("utf-8-sig"))
            media = "text/csv"
        else:
            from openpyxl import Workbook
            from openpyxl.styles import Font
            from openpyxl.utils import get_column_letter
            book = Workbook()
            sheet = book.active
            sheet.title = "Attendance"
            sheet.append(["Academic attendance — " + report_type])
            sheet.append(["Generated UTC", datetime.now(timezone.utc).isoformat()])
            sheet.append(["Filters", safe_cell(str({k: v for k, v in f.items() if v is not None}))])
            sheet.append(columns)
            sheet.freeze_panes = "A5"
            for cell in sheet[4]:
                cell.font = Font(bold=True)
            for index, col in enumerate(columns, 1):
                sheet.column_dimensions[get_column_letter(index)].width = max(16, len(col) + 4)
            for row in formatted:
                sheet.append([safe_cell(row.get(c)) for c in columns])
                sheet.cell(sheet.max_row, columns.index("percentage") + 1).number_format = '0.00"%"'
            if report_type == "lecture" and formatted:
                lectures = sorted({(str(r["local_date"]), r["lecture_id"]) for r in formatted})
                students = {(r["student_id"], r["student_name"], r["prn"], r["roll_number"]) for r in formatted}
                matrix = book.create_sheet("Lecture matrix")
                if (len(students) + 1) * (len(lectures) + 4) > 50000:
                    matrix.append(["Matrix exceeds the size limit. Narrow the report filters."])
                else:
                    matrix.append(["Student", "PRN", "Roll"] + [f"{day} {lid[:8]}" for day, lid in lectures])
                    values = {(r["student_id"], r["lecture_id"]): r["present"] for r in formatted}
                    for sid, name, prn, roll in sorted(students):
                        matrix.append([safe_cell(name), safe_cell(prn), safe_cell(roll)] + [
                            ("Present" if values[(sid, lid)] else "Absent") if (sid, lid) in values else "—"
                            for _, lid in lectures])
                    matrix.freeze_panes = "D2"
                    for cell in matrix[1]:
                        cell.font = Font(bold=True)
            book.save(output)
            media = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        output.seek(0)
        audit(db, user.id, "ACADEMIC_EXPORT", report_type, format)
        db.commit()
        return StreamingResponse(output, media_type=media, headers={
            "Content-Disposition": f'attachment; filename="attendance-{report_type}.{format}"',
            "Cache-Control": "no-store"})

    return r
