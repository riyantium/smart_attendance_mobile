import time
import uuid

from app.security import issue_payload

from .conftest import login


def auth(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def start_session(client, faculty):
    response = client.post("/sessions/start", headers=auth(faculty), json={"subject": "Testing"})
    assert response.status_code == 200, response.text
    return response.json()


def qr(client, faculty, session_id):
    response = client.get(f"/sessions/{session_id}/qr", headers=auth(faculty))
    assert response.status_code == 200, response.text
    return response.json()["qr_token"]


def test_health_and_authentication_and_role_authorization(client):
    assert client.get("/health").json()["ok"] is True
    assert client.post("/auth/demo-login", json={"user_id": "unknown"}).status_code == 401
    student = login(client, "student-1")
    assert client.post("/sessions/start", headers=auth(student), json={"subject": "Nope"}).status_code == 403
    assert client.post("/attendance/verify", json={}).status_code == 401


def test_session_creation_and_closure(client):
    faculty = login(client, "faculty-1")
    session = start_session(client, faculty)
    assert uuid.UUID(session["ble_id"])
    assert session["expires_at"] > session["opened_at"]
    closed = client.post(f"/sessions/{session['session_id']}/close", headers=auth(faculty))
    assert closed.status_code == 200
    assert client.get(f"/sessions/{session['session_id']}/qr", headers=auth(faculty)).status_code == 409


def test_valid_qr_ble_attendance_and_duplicate_prevention(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    payload = {
        "qr_token": qr(client, faculty, session["session_id"]),
        "ble_id": session["ble_id"],
        "ble_challenge": "development-placeholder-1234",
    }
    first = client.post("/attendance/verify", headers=auth(student), json=payload)
    assert first.status_code == 200, first.text
    assert first.json()["verification_mode"] == "prototype"
    second = client.post("/attendance/verify", headers=auth(student), json=payload)
    assert second.status_code == 409
    records = client.get(f"/attendance/{session['session_id']}", headers=auth(faculty))
    assert records.status_code == 200
    assert len(records.json()) == 1


def test_invalid_expired_and_mismatched_qr_tokens(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    token = qr(client, faculty, session["session_id"])
    bad_signature = token[:-1] + ("0" if token[-1] != "0" else "1")
    common = {"ble_id": session["ble_id"], "ble_challenge": "development-placeholder-1234"}
    assert client.post("/attendance/verify", headers=auth(student), json={"qr_token": bad_signature, **common}).status_code == 400
    expired = issue_payload(
        {"typ": "attendance_qr", "session_id": session["session_id"], "nonce": "wrong", "ble_id": session["ble_id"], "exp": int(time.time()) - 1},
        client.app.state.settings,
    )
    assert client.post("/attendance/verify", headers=auth(student), json={"qr_token": expired, **common}).status_code == 400
    mismatch = {"qr_token": token, "ble_id": "wrong", "ble_challenge": common["ble_challenge"]}
    assert client.post("/attendance/verify", headers=auth(student), json=mismatch).status_code == 400


def test_session_expiry(client):
    settings = client.app.state.settings
    settings.session_ttl_seconds = -1
    faculty = login(client, "faculty-1")
    session = start_session(client, faculty)
    assert client.get(f"/sessions/{session['session_id']}/qr", headers=auth(faculty)).status_code == 409


def test_fallback_requires_student_submission_and_faculty_confirmation(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    created = client.post("/faculty-codes", headers=auth(faculty), json={"student_id": "student-1"})
    assert created.status_code == 200
    code = created.json()
    submitted = client.post(f"/faculty-codes/{code['code_id']}/verify", headers=auth(student), json={"code": code["code"]})
    assert submitted.json()["status"] == "PENDING_INSPECTION"
    confirmed = client.post(f"/faculty-codes/{code['code_id']}/confirm", headers=auth(faculty))
    assert confirmed.status_code == 200
    assert confirmed.json()["method"] == "FACULTY_CODE"
    assert client.get(f"/attendance/{session['session_id']}", headers=auth(faculty)).json()[0]["method"] == "FACULTY_CODE"


def test_fallback_code_works_across_devices_and_requires_faculty_approval(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    other_student = login(client, "student-2")
    session = start_session(client, faculty)
    created = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": session["session_id"]},
    )
    assert created.status_code == 200
    code = created.json()

    assert client.post(
        "/faculty-codes/submit",
        headers=auth(other_student),
        json={"code": code["code"]},
    ).status_code == 403
    submitted = client.post(
        "/faculty-codes/submit",
        headers=auth(student),
        json={"code": code["code"]},
    )
    assert submitted.status_code == 200
    assert client.post(
        f"/faculty-codes/{code['code_id']}/confirm", headers=auth(other_student)
    ).status_code == 403
    pending = client.get(
        f"/faculty-codes/pending?session_id={session['session_id']}",
        headers=auth(faculty),
    )
    assert pending.status_code == 200
    assert pending.json()[0]["student_id"] == "student-1"
    approved = client.post(
        f"/faculty-codes/{code['code_id']}/confirm", headers=auth(faculty)
    )
    assert approved.status_code == 200
    assert approved.json()["method"] == "FACULTY_CODE"
    assert client.post(
        "/faculty-codes/submit", headers=auth(student), json={"code": code["code"]}
    ).status_code == 400


def test_fallback_rejection_and_expiry_are_single_use(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    first = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": session["session_id"]},
    ).json()
    assert client.post(
        "/faculty-codes/submit", headers=auth(student), json={"code": first["code"]}
    ).status_code == 200
    rejected = client.post(
        f"/faculty-codes/{first['code_id']}/reject",
        headers=auth(faculty),
        json={"reason": "Student identity could not be confirmed"},
    )
    assert rejected.status_code == 200
    assert client.post(
        "/faculty-codes/submit", headers=auth(student), json={"code": first["code"]}
    ).status_code == 400

    second = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": session["session_id"]},
    ).json()
    with client.app.state.session_factory() as db:
        from app.models import FallbackCode
        from datetime import datetime, timedelta, timezone

        row = db.get(FallbackCode, second["code_id"])
        row.expires_at = datetime.now(timezone.utc).replace(tzinfo=None) - timedelta(seconds=1)
        db.commit()
    expired = client.post(
        "/faculty-codes/submit", headers=auth(student), json={"code": second["code"]}
    )
    assert expired.status_code == 400


def test_fallback_submission_is_invalidated_after_attendance_is_recorded(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    session = start_session(client, faculty)
    code = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": session["session_id"]},
    ).json()
    token = qr(client, faculty, session["session_id"])
    marked = client.post(
        "/attendance/verify",
        headers=auth(student),
        json={"qr_token": token, "ble_id": session["ble_id"], "ble_challenge": "development-placeholder-1234"},
    )
    assert marked.status_code == 200, marked.text
    assert client.post(
        "/faculty-codes/submit", headers=auth(student), json={"code": code["code"]}
    ).status_code == 400

    assert client.post(f"/sessions/{session['session_id']}/close", headers=auth(faculty)).status_code == 200
    session2 = start_session(client, faculty)
    code2 = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": session2["session_id"]},
    ).json()
    token2 = qr(client, faculty, session2["session_id"])
    assert client.post(
        "/attendance/verify",
        headers=auth(student),
        json={"qr_token": token2, "ble_id": session2["ble_id"], "ble_challenge": "development-placeholder-1234"},
    ).status_code == 200
    assert client.post(
        f"/faculty-codes/{code2['code_id']}/verify",
        headers=auth(student),
        json={"code": code2["code"]},
    ).status_code == 400

