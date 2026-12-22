from datetime import timedelta

from app.main import utc_now
from app.models import AttendanceRecord, AttendanceSession, AuditLog, User
from .conftest import login
from .test_api import auth, qr, start_session


def test_recover_close_without_local_keys_preserves_history(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    sid = session["session_id"]
    response = client.post("/attendance/verify", headers=auth(student), json={
        "qr_token": qr(client, faculty, sid),
        "ble_id": session["ble_id"],
        "ble_challenge": "development-placeholder-1234",
    })
    assert response.status_code == 200
    # A reopened client needs only its authenticated identity.
    recovered = client.get("/sessions?status=active", headers=auth(faculty)).json()
    assert [row["session_id"] for row in recovered] == [sid]
    assert "faculty_public_key" not in recovered[0]
    assert client.post(f"/sessions/{sid}/close", headers=auth(student)).status_code == 403
    assert client.post(f"/sessions/{sid}/close", headers=auth(faculty)).status_code == 200
    assert client.get("/sessions?status=active", headers=auth(faculty)).json() == []
    assert start_session(client, faculty)["session_id"] != sid
    with client.app.state.session_factory() as db:
        assert db.query(AttendanceRecord).filter_by(session_id=sid).count() == 1
        assert db.query(AuditLog).filter_by(action="SESSION_CLOSED", target=sid).count() == 1


def test_recovery_ownership_expiry_and_missing_key(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    now = utc_now()
    with client.app.state.session_factory() as db:
        db.add(User(id="other-faculty", username="other-faculty", name="Other",
                    role="faculty", created_at=now, updated_at=now))
        db.commit()
    other = login(client, "other-faculty")
    session = start_session(client, faculty)
    sid = session["session_id"]
    assert client.get("/sessions?status=active", headers=auth(other)).json() == []
    assert client.post(f"/sessions/{sid}/close", headers=auth(other)).status_code == 404
    client.app.state.settings.ble_verification_mode = "secure_gatt"
    token = qr(client, faculty, sid)
    challenge = client.post(f"/sessions/{sid}/proximity-challenges",
                            headers=auth(student), json={"qr_token": token})
    assert challenge.status_code == 409
    with client.app.state.session_factory() as db:
        db.get(AttendanceSession, sid).expires_at = now - timedelta(seconds=1)
        db.commit()
    assert client.get("/sessions?status=active", headers=auth(faculty)).json() == []
    assert start_session(client, faculty)["session_id"] != sid
