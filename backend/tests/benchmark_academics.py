"""Run with python -m tests.benchmark_academics from backend. Uses a temporary SQLite DB."""
from datetime import date, datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from time import perf_counter

from sqlalchemy import create_engine, func, select
from sqlalchemy.orm import Session
from app.db import Base
from app import academics as a
from app.models import User, AttendanceSession, AttendanceRecord
from app.academic_service import opportunities

def main():
    with TemporaryDirectory() as directory:
        engine = create_engine(f"sqlite:///{Path(directory) / 'benchmark.db'}")
        Base.metadata.create_all(engine)
        now, day = datetime.utcnow(), date.today()
        with Session(engine) as db:
            db.execute(User.__table__.insert(), [
                dict(id=f"s{i}", name=f"Synthetic student {i}", role="student", active=True,
                     created_at=now, updated_at=now, failed_login_attempts=0) for i in range(500)] +
                [dict(id=f"f{i}", name=f"Synthetic faculty {i}", role="faculty", active=True,
                      created_at=now, updated_at=now, failed_login_attempts=0) for i in range(30)] +
                [dict(id="admin", name="Synthetic admin", role="admin", active=True,
                      created_at=now, updated_at=now, failed_login_attempts=0)])
            def insert(table, rows):
                db.execute(table.insert(), [dict(active=True, **r) for r in rows])
            insert(a.departments, [dict(id=f"d{i}", name=f"Department {i}", code=f"D{i}") for i in range(3)])
            insert(a.years, [dict(id="year", name="Year", starts_on=day, ends_on=day + timedelta(days=365))])
            insert(a.programs, [dict(id=f"p{i}", department_id=f"d{i}", name="Program", code="P") for i in range(3)])
            insert(a.semesters, [dict(id=f"sem{i}", year_id="year", program_id=f"p{i}", study_year=2, number=3) for i in range(3)])
            insert(a.divisions, [dict(id=f"div{i}", semester_id=f"sem{i%3}", name=f"Division {i}") for i in range(6)])
            insert(a.subjects, [dict(id=f"sub{i}", program_id=f"p{i}", name="Synthetic subject", code="S", classification="theory") for i in range(3)])
            insert(a.students, [dict(id=f"sp{i}", user_id=f"s{i}", prn=f"PRN{i}", roll_number=str(i)) for i in range(500)])
            insert(a.faculty, [dict(id=f"fp{i}", user_id=f"f{i}", department_id=f"d{i%3}", institutional_id=f"F{i}") for i in range(30)])
            insert(a.offerings, [dict(id=f"o{i}", subject_id=f"sub{i%3}", division_id=f"div{i%6}", batch_id=None) for i in range(6)])
            db.execute(AttendanceSession.__table__.insert(), [dict(id=f"sess{i}", faculty_id=f"f{i%30}",
                subject="Synthetic", nonce=f"n{i}", ble_id=f"b{i}", opened_at=now, expires_at=now, closed_at=now) for i in range(100)])
            insert(a.lectures, [dict(id=f"l{i}", offering_id=f"o{i%6}", faculty_id=f"fp{i%30}",
                timetable_id=None, local_date=day, starts_at=now, ends_at=now + timedelta(hours=1),
                state="FINALIZED", session_id=f"sess{i}") for i in range(100)])
            db.execute(a.eligibility.insert(), [dict(lecture_id=f"l{i}", student_id=f"sp{j}") for i in range(100) for j in range(500)])
            db.execute(AttendanceRecord.__table__.insert(), [dict(session_id=f"sess{i}", student_id=f"s{j}",
                method="SYNTHETIC", marked_at=now) for i in range(100) for j in range(500)])
            db.commit()
            admin = db.get(User, "admin")
            for label, filters in (("overview", {}), ("filtered", {"department_id": "d1"})):
                start = perf_counter()
                q = opportunities(db, filters, admin).subquery()
                total, present = db.execute(select(func.count(), func.sum(q.c.present)).select_from(q)).one()
                print(f"{label}: {total} opportunities, {present} present, {(perf_counter()-start)*1000:.1f} ms")
            start = perf_counter()
            rows = db.execute(select(q.c.student_id, func.count(), func.sum(q.c.present))
                .group_by(q.c.student_id).order_by(q.c.student_id)).all()
            print(f"filtered report: {len(rows)} rows, {(perf_counter()-start)*1000:.1f} ms")
        engine.dispose()

if __name__ == "__main__":
    main()
