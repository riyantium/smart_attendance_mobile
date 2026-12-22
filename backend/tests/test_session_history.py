from datetime import timedelta

from app.main import utc_now
from app.models import AttendanceSession, User
from .conftest import login
from .test_api import auth, qr, start_session


def test_history_preserves_records_and_is_owner_scoped(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    first = start_session(client, faculty)
    sid = first["session_id"]
    assert client.post("/attendance/verify", headers=auth(student), json={
        "qr_token": qr(client, faculty, sid), "ble_id": first["ble_id"],
        "ble_challenge": "development-placeholder-1234",
    }).status_code == 200
    assert client.post(f"/sessions/{sid}/close", headers=auth(faculty)).status_code == 200
    second = start_session(client, faculty)
    with client.app.state.session_factory() as db:
        db.get(AttendanceSession, second["session_id"]).expires_at = utc_now() - timedelta(seconds=1)
        db.add(User(id="faculty-other", username="faculty-other", name="Other", role="faculty",
                    created_at=utc_now(), updated_at=utc_now()))
        db.commit()
    other = login(client, "faculty-other")
    start_session(client, other)
    rows = client.get("/sessions", headers=auth(faculty)).json()
    assert {row["session_id"] for row in rows} == {sid, second["session_id"]}
    assert {row["status"] for row in rows} == {"closed", "expired"}
    assert all("nonce" not in row and "faculty_public_key" not in row for row in rows)
    records = client.get(f"/attendance/{sid}", headers=auth(faculty)).json()
    assert len(records) == 1 and records[0]["student_id"] == "student-1"
    assert client.get(f"/attendance/{sid}", headers=auth(other)).status_code == 404
    assert len(client.get("/sessions?search=Test&status=closed", headers=auth(faculty)).json()) == 1
    assert len(client.get("/sessions?status=expired&sort=oldest", headers=auth(faculty)).json()) == 1
    assert client.get("/sessions?limit=0", headers=auth(faculty)).status_code == 200
    assert client.get("/sessions", headers=auth(student)).status_code == 403
    assert client.get(f"/attendance/{sid}", headers=auth(student)).status_code == 403
    assert client.get("/sessions").status_code == 401
    # Merely browsing expired history does not write to the database.
    with client.app.state.session_factory() as db:
        assert db.get(AttendanceSession, second["session_id"]).closed_at is None


def test_empty_history(client):
    faculty = login(client, "faculty-1")
    assert client.get("/sessions", headers=auth(faculty)).json() == []
