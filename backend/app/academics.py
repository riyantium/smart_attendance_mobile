"""Additive academic schema. Legacy attendance has no academic link."""
from sqlalchemy import (Table, Column, String, Integer, Boolean, Date, DateTime,
                        Time, ForeignKey, UniqueConstraint, Index, Text, CheckConstraint)
from .db import Base, UTCDateTime

metadata = Base.metadata
academic_tables = {}

def entity(name, *columns, unique=()):
    table = Table("academic_" + name, metadata,
                  Column("id", String(100), primary_key=True),
                  *columns, Column("active", Boolean, nullable=False, default=True),
                  *(UniqueConstraint(*keys) for keys in unique))
    academic_tables[name] = table
    return table

def label(name="name"):
    return Column(name, String(200), nullable=False)

def ref(name, target, nullable=False):
    return Column(name, String(100), ForeignKey(target), nullable=nullable, index=True)

def ar(name, target, nullable=False):
    return ref(name, "academic_" + target + ".id", nullable)

departments = entity("departments", label(), label("code"), unique=(("code",),))
years = entity("years", label(), Column("starts_on", Date, nullable=False),
               Column("ends_on", Date, nullable=False), unique=(("name",),))
programs = entity("programs", ar("department_id", "departments"), label(), label("code"),
                  unique=(("department_id", "code"),))
semesters = entity("semesters", ar("year_id", "years"), ar("program_id", "programs"),
                   Column("study_year", Integer, nullable=False), Column("number", Integer, nullable=False),
                   unique=(("year_id", "program_id", "number"),))
divisions = entity("divisions", ar("semester_id", "semesters"), label(),
                   unique=(("semester_id", "name"),))
batches = entity("batches", ar("division_id", "divisions"), label(),
                 unique=(("division_id", "name"),))
subjects = entity("subjects", ar("program_id", "programs"), label(), label("code"),
                  label("classification"), unique=(("program_id", "code"),))
students = entity("students", ref("user_id", "users.id"), label("prn"),
                  label("roll_number"), unique=(("user_id",), ("prn",)))
faculty = entity("faculty", ref("user_id", "users.id"), ar("department_id", "departments"),
                 label("institutional_id"), unique=(("user_id",), ("institutional_id",)))
offerings = entity("offerings", ar("subject_id", "subjects"), ar("division_id", "divisions"),
                   ar("batch_id", "batches", True), unique=())
assignments = entity("assignments", ar("offering_id", "offerings"), ar("faculty_id", "faculty"),
                     Column("starts_on", Date, nullable=False), Column("ends_on", Date),
                     unique=(("offering_id", "faculty_id", "starts_on"),))
enrollments = entity("enrollments", ar("offering_id", "offerings"), ar("student_id", "students"),
                     Column("starts_on", Date, nullable=False), Column("ends_on", Date),
                     unique=(("offering_id", "student_id", "starts_on"),))
class_enrollments = entity("class_enrollments", ar("division_id", "divisions"), ar("batch_id", "batches", True),
    ar("student_id", "students"), label("roll_number"), Column("starts_on", Date, nullable=False),
    Column("ends_on", Date), unique=(("division_id", "roll_number", "starts_on"),
                                    ("division_id", "student_id", "starts_on")))
timetables = entity("timetables", ar("offering_id", "offerings"), ar("faculty_id", "faculty"),
                    Column("weekday", Integer), Column("starts_at", Time, nullable=False),
                    Column("ends_at", Time, nullable=False), label("room"),
                    Column("starts_on", Date, nullable=False), Column("ends_on", Date, nullable=False),
                    Column("one_date", Date))
lectures = entity("lectures", ar("offering_id", "offerings"), ar("faculty_id", "faculty"),
                  ar("timetable_id", "timetables", True), Column("local_date", Date, nullable=False),
                  Column("starts_at", UTCDateTime(), nullable=False), Column("ends_at", UTCDateTime(), nullable=False), label("state"),
                  Column("reason", Text), ref("session_id", "attendance_sessions.id", True),
                  unique=(("session_id",), ("timetable_id", "local_date"), ("offering_id", "starts_at")))
eligibility = Table("academic_eligibility", metadata,
                    Column("lecture_id", String(100), ForeignKey(lectures.c.id), primary_key=True),
                    Column("student_id", String(100), ForeignKey(students.c.id), primary_key=True))
corrections = entity("corrections", ar("lecture_id", "lectures"), ar("student_id", "students"),
                     ref("actor_id", "users.id"), label("decision"), Column("reason", Text, nullable=False),
                     Column("created_at", UTCDateTime(), nullable=False))
Index("ix_academic_lecture_state_date", lectures.c.state, lectures.c.local_date)
Index("ix_academic_enrollment_dates", enrollments.c.offering_id, enrollments.c.starts_on, enrollments.c.ends_on)
