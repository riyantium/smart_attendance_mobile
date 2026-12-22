"""Explicit local demo structure. Never runs at startup."""
import argparse
from datetime import date, time
from uuid import NAMESPACE_URL, uuid5
from sqlalchemy import select, text
from .config import get_settings
from .db import create_database
from . import academics as a
from .models import User

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--confirm-local-demo", action="store_true", required=True)
    p.add_argument("--faculty-user")
    p.add_argument("--student-user")
    args = p.parse_args()
    settings = get_settings()
    if settings.production or not settings.sqlalchemy_url.startswith("sqlite:///"):
        raise SystemExit("Demo seeding is restricted to local SQLite development.")
    engine, factory = create_database(settings, False)
    def ident(key):
        return uuid5(NAMESPACE_URL, "smart-attendance-demo/" + key).hex
    with factory() as db:
        if db.execute(text("SELECT version_num FROM alembic_version")).scalar_one() != "0004_academic":
            raise SystemExit("Upgrade the local database first.")
        def add(table, key, **values):
            id = ident(key)
            if not db.scalar(select(table.c.id).where(table.c.id == id)):
                db.execute(table.insert().values(id=id, **values))
            return id
        dep = add(a.departments, "department", name="Demo AI and Data Science", code="DEMO-AIDS")
        year = add(a.years, "year", name="Demo academic year", starts_on=date(2026, 1, 1), ends_on=date(2027, 12, 31))
        program = add(a.programs, "program", department_id=dep, name="Demo B.Tech", code="DEMO-BT")
        semester = add(a.semesters, "semester", year_id=year, program_id=program, study_year=2, number=3)
        divisions = [add(a.divisions, "division" + n, semester_id=semester, name=n) for n in ("A", "B")]
        batches = [add(a.batches, "batch" + n, division_id=divisions[0], name=n) for n in ("B1", "B2")]
        subjects = [add(a.subjects, "subject" + n, program_id=program, name="Demo " + n, code="DEMO-" + n,
                        classification=c) for n, c in (("Theory", "theory"), ("Lab", "practical"))]
        offerings = [add(a.offerings, "offering" + str(i), subject_id=sub,
                         division_id=divisions[0], batch_id=None if i == 0 else batches[0])
                     for i, sub in enumerate(subjects)]
        if args.faculty_user:
            user = db.get(User, args.faculty_user)
            if not user or user.role != "faculty":
                raise SystemExit("Faculty account not found.")
            fid = db.scalar(select(a.faculty.c.id).where(a.faculty.c.user_id == user.id)) or add(
                a.faculty, "faculty/" + user.id, user_id=user.id, department_id=dep, institutional_id="DEMO-" + user.id)
            for i, offering in enumerate(offerings):
                add(a.assignments, "assignment/" + user.id + str(i), offering_id=offering,
                    faculty_id=fid, starts_on=date(2026, 1, 1))
                add(a.timetables, "schedule/" + user.id + str(i), offering_id=offering, faculty_id=fid,
                    weekday=i, starts_at=time(10), ends_at=time(11), room="Demo room",
                    starts_on=date(2026, 1, 1), ends_on=date(2027, 12, 31))
        if args.student_user:
            user = db.get(User, args.student_user)
            if not user or user.role != "student":
                raise SystemExit("Student account not found.")
            sid = db.scalar(select(a.students.c.id).where(a.students.c.user_id == user.id)) or add(
                a.students, "student/" + user.id, user_id=user.id, prn="DEMO-" + user.id, roll_number="1")
            add(a.class_enrollments, "class/" + user.id, student_id=sid, division_id=divisions[0],
                batch_id=batches[0], roll_number="DEMO-" + user.id, starts_on=date(2026, 1, 1))
            for i, offering in enumerate(offerings):
                add(a.enrollments, "enrollment/" + user.id + str(i), offering_id=offering,
                    student_id=sid, starts_on=date(2026, 1, 1))
        db.commit()
    engine.dispose()
    print("Local demo structure ready. No attendance records were created.")

if __name__ == "__main__":
    main()
