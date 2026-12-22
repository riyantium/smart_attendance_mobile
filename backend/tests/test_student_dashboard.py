from datetime import timedelta

from app.main import utc_now
from app.models import AttendanceRecord
from sqlalchemy import select
from .conftest import login
from .test_api import auth, qr, start_session


def mark(client, faculty_token, student_token, subject):
    session = start_session(client, faculty_token)
    with client.app.state.session_factory() as db:
        from app.models import AttendanceSession
        db.get(AttendanceSession, session["session_id"]).subject = subject
        db.commit()
    response = client.post(
        "/attendance/verify",
        headers=auth(student_token),
        json={
            "qr_token": qr(client, faculty_token, session["session_id"]),
            "ble_id": session["ble_id"],
            "ble_challenge": "development-placeholder-1234",
        },
    )
    assert response.status_code == 200, response.text
    client.post(f"/sessions/{session['session_id']}/close", headers=auth(faculty_token))
    return session


def test_dashboard_is_student_scoped_and_calculates_subjects_and_week(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    other = login(client, "student-2")
    first = mark(client, faculty, student, "Mathematics")
    second = mark(client, faculty, student, "Mathematics")
    mark(client, faculty, other, "Private subject")
    with client.app.state.session_factory() as db:
        old = db.scalar(select(AttendanceRecord).where(AttendanceRecord.session_id == second["session_id"]))
        old.marked_at = utc_now() - timedelta(days=10)
        db.commit()

    response = client.get("/attendance/dashboard", headers=auth(student))
    assert response.status_code == 200
    body = response.json()
    assert body["student_name"] == "Aarav Patil"
    assert body["total_sessions"] == 2
    assert body["sessions_this_week"] == 1
    assert body["subject_counts"] == {"Mathematics": 2}
    assert {row["session_id"] for row in body["records"]} == {first["session_id"], second["session_id"]}
    assert body["records"][0]["marked_at"] >= body["records"][1]["marked_at"]
    assert all(row["subject"] == "Mathematics" for row in body["records"])
    assert all("ble_id" not in row and "qr_token" not in row for row in body["records"])
    assert body["timezone"] == "UTC"
    assert client.get("/attendance/dashboard", headers=auth(other)).json()["total_sessions"] == 1


def test_dashboard_requires_student_role_and_empty_history(client):
    faculty = login(client, "faculty-1")
    assert client.get("/attendance/dashboard", headers=auth(faculty)).status_code == 403
    assert client.get("/attendance/dashboard").status_code == 401
    student = login(client, "student-1")
    body = client.get("/attendance/dashboard", headers=auth(student)).json()
    assert body["total_sessions"] == 0
    assert body["records"] == []
    assert body["subject_counts"] == {}
