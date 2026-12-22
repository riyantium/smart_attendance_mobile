"""Academic authorization, eligibility and reporting helpers."""
from datetime import date, datetime, timezone
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from sqlalchemy import and_, func, select
from . import academics as a
from .models import AttendanceRecord, User

def fail(message, status=400):
    raise HTTPException(status_code=status, detail=message)

def row(db, table, id):
    result = db.execute(select(table).where(table.c.id == id)).mappings().first()
    if not result:
        fail("Academic entity not found", 404)
    return result

def faculty_id(db, user):
    value = db.scalar(select(a.faculty.c.id).where(a.faculty.c.user_id == user.id, a.faculty.c.active.is_(True)))
    if not value:
        fail("Faculty profile required", 403)
    return value

def student_id(db, user):
    value = db.scalar(select(a.students.c.id).where(a.students.c.user_id == user.id, a.students.c.active.is_(True)))
    if not value:
        fail("Student profile required", 403)
    return value

def assigned(db, offering, faculty, day):
    c = a.assignments.c
    return db.scalar(select(c.id).where(c.offering_id == offering, c.faculty_id == faculty,
        c.active.is_(True), c.starts_on <= day, (c.ends_on.is_(None) | (c.ends_on >= day)))) is not None

def authorize_lecture(db, lecture, user):
    if user.role != "admin" and (user.role != "faculty" or
        lecture["faculty_id"] != faculty_id(db, user) or
        not assigned(db, lecture["offering_id"], lecture["faculty_id"], lecture["local_date"])):
        fail("Lecture is outside your assignments", 403)

def eligible_session(db, session_id, user_id):
    lecture = db.scalar(select(a.lectures.c.id).where(a.lectures.c.session_id == session_id))
    if lecture is None:
        return  # Legacy session remains compatible.
    match = db.scalar(select(a.eligibility.c.student_id).join(a.students,
        a.students.c.id == a.eligibility.c.student_id).where(
        a.eligibility.c.lecture_id == lecture, a.students.c.user_id == user_id))
    if not match:
        fail("Student is not eligible for this lecture", 403)

def finalize_session(db, session_id):
    db.execute(a.lectures.update().where(a.lectures.c.session_id == session_id,
        a.lectures.c.state == "CONDUCTING").values(state="FINALIZED"))

def local_day(settings):
    return datetime.now(ZoneInfo(settings.institution_timezone)).date()

def opportunities(db, filters, user):
    """One row per frozen eligible student and finalized lecture."""
    l, e, s, o = a.lectures.c, a.eligibility.c, a.students.c, a.offerings.c
    latest = select(a.corrections.c.decision).where(
        a.corrections.c.lecture_id == l.id, a.corrections.c.student_id == s.id
    ).order_by(a.corrections.c.created_at.desc(), a.corrections.c.id.desc()).limit(1).correlate(a.lectures, a.students).scalar_subquery()
    record = select(AttendanceRecord.id).where(AttendanceRecord.session_id == l.session_id,
        AttendanceRecord.student_id == s.user_id).correlate(a.lectures, a.students).exists()
    from sqlalchemy import case
    present = case((latest == "PRESENT", 1), (latest == "ABSENT", 0), (record, 1), else_=0)
    q = select(l.id.label("lecture_id"), l.local_date, o.id.label("offering_id"),
        a.subjects.c.name.label("subject"), a.subjects.c.classification, s.id.label("student_id"),
        s.user_id, User.name.label("student_name"), s.prn, s.roll_number,
        o.division_id, o.batch_id, a.semesters.c.id.label("semester_id"),
        a.semesters.c.year_id, a.programs.c.department_id, present.label("present")
    ).select_from(a.lectures.join(a.eligibility, e.lecture_id == l.id)
        .join(a.students, s.id == e.student_id).join(User.__table__, User.id == s.user_id)
        .join(a.offerings, o.id == l.offering_id)
        .join(a.subjects, a.subjects.c.id == o.subject_id)).where(l.state == "FINALIZED")
    if user.role == "student":
        q = q.where(s.user_id == user.id)
    elif user.role == "faculty":
        q = q.where(l.faculty_id == faculty_id(db, user))
    elif user.role != "admin":
        fail("Forbidden", 403)
    for key, column in (("offering_id", l.offering_id), ("division_id", o.division_id),
                        ("batch_id", o.batch_id), ("student_id", s.id), ("lecture_id", l.id)):
        if filters.get(key):
            q = q.where(column == filters[key])
    q = q.join(a.divisions, a.divisions.c.id == o.division_id).join(a.semesters,
        a.semesters.c.id == a.divisions.c.semester_id).join(a.programs,
        a.programs.c.id == a.semesters.c.program_id)
    for key, col in (("year_id", a.semesters.c.year_id), ("semester_id", a.semesters.c.id),
                     ("department_id", a.programs.c.department_id)):
        if filters.get(key):
            q = q.where(col == filters[key])
    if filters.get("from_date"):
        q = q.where(l.local_date >= filters["from_date"])
    if filters.get("to_date"):
        q = q.where(l.local_date <= filters["to_date"])
    if filters.get("student_search"):
        q = q.where(User.name.icontains(filters["student_search"], autoescape=True) |
                    s.prn.icontains(filters["student_search"], autoescape=True))
    return q

def planning(present, total, threshold):
    import math
    target = threshold / 100
    if not total:
        return {"consecutive_present_needed": None, "future_misses_allowed": None}
    needed = 0 if present / total >= target else (
        None if target == 1 else math.ceil((target * total - present) / (1 - target) - 1e-9))
    misses = max(0, math.floor(present / target - total + 1e-9))
    return {"consecutive_present_needed": needed, "future_misses_allowed": misses}
