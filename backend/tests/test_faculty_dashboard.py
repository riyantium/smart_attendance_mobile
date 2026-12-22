from datetime import datetime, timedelta, timezone
from time import perf_counter

from app.main import utc_now
from app.models import AttendanceSession, User
from .conftest import login
from .test_api import auth, qr, start_session


def test_faculty_dashboard_is_aggregated_owner_scoped_and_counts_pending(client):
    faculty = login(client, "faculty-1")
    student = login(client, "student-1")
    with client.app.state.session_factory() as db:
        now = utc_now()
        db.add(User(id="faculty-2", username="faculty-2", name="Other Faculty", role="faculty", created_at=now, updated_at=now))
        db.commit()
    other_faculty = login(client, "faculty-2")
    admin = login(client, "admin-1")

    closed = start_session(client, faculty)
    marked = client.post(
        "/attendance/verify",
        headers=auth(student),
        json={
            "qr_token": qr(client, faculty, closed["session_id"]),
            "ble_id": closed["ble_id"],
            "ble_challenge": "development-placeholder-1234",
        },
    )
    assert marked.status_code == 200
    assert client.post(f"/sessions/{closed['session_id']}/close", headers=auth(faculty)).status_code == 200

    # The application permits only one globally open session. Create the
    # unrelated faculty session before the session whose pending fallback we
    # want to count, otherwise start_session() would close it as part of the
    # normal single-session lifecycle.
    other = start_session(client, other_faculty)
    assert client.post(f"/sessions/{other['session_id']}/close", headers=auth(other_faculty)).status_code == 200

    active = start_session(client, faculty)
    pending = client.post(
        "/faculty-codes",
        headers=auth(faculty),
        json={"student_id": "student-1", "session_id": active["session_id"]},
    )
    assert pending.status_code == 200
    assert client.post(
        f"/faculty-codes/{pending.json()['code_id']}/verify",
        headers=auth(student),
        json={"code": pending.json()["code"]},
    ).status_code == 200
    with client.app.state.session_factory() as db:
        now = utc_now()
        db.add(AttendanceSession(
            id="expired-manual",
            subject="Expired subject",
            faculty_id="faculty-1",
            nonce="expired-nonce",
            ble_id="expired-ble",
            opened_at=now - timedelta(days=1),
            expires_at=now - timedelta(seconds=1),
        ))
        db.commit()

    response = client.get("/faculty/dashboard", headers=auth(faculty))
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["faculty_name"] == "Demo Faculty"
    assert body["total_sessions"] == 3
    assert body["closed_sessions"] == 1
    assert body["expired_sessions"] == 1
    assert body["active_sessions"] == 1
    assert body["attendance_records"] == 1
    assert body["unique_students"] == 1
    assert body["pending_fallbacks"] == 1
    assert body["recent_sessions"][0]["session_id"] == active["session_id"]
    assert len(body["recent_sessions"]) <= 10
    assert all("ble_id" not in row and "nonce" not in row for row in body["recent_sessions"])
    assert client.get("/faculty/dashboard", headers=auth(other_faculty)).json()["total_sessions"] == 1
    assert client.get("/faculty/dashboard", headers=auth(student)).status_code == 403
    assert client.get("/faculty/dashboard", headers=auth(admin)).status_code == 403
    assert client.get("/faculty/dashboard").status_code == 401


def test_faculty_dashboard_empty_state(client):
    faculty = login(client, "faculty-1")
    body = client.get("/faculty/dashboard", headers=auth(faculty)).json()
    assert body["total_sessions"] == 0
    assert body["attendance_records"] == 0
    assert body["pending_fallbacks"] == 0
    assert body["recent_sessions"] == []


def test_faculty_dashboard_benchmark_replaces_n_plus_one_reads(client, capsys):
    """Record a local before/after comparison for the dashboard contract.

    The baseline models the former client behavior (session list plus one
    attendance request per session). The consolidated endpoint is the new
    single request. This is a measurement, not a performance gate: CI hosts
    vary, but the output is retained for the phase report.
    """
    faculty = login(client, "faculty-1")
    now = datetime.now(timezone.utc).replace(tzinfo=None)
    with client.app.state.session_factory() as db:
        for index in range(20):
            db.add(AttendanceSession(
                id=f"benchmark-{index}",
                subject=f"Benchmark {index}",
                faculty_id="faculty-1",
                nonce=f"nonce-{index}",
                ble_id=f"ble-{index}",
                opened_at=now - timedelta(minutes=index),
                expires_at=now + timedelta(hours=1),
            ))
        db.commit()

    start = perf_counter()
    sessions = client.get("/sessions", headers=auth(faculty)).json()
    for row in sessions:
        assert client.get(f"/attendance/{row['session_id']}", headers=auth(faculty)).status_code == 200
    n_plus_one_ms = (perf_counter() - start) * 1000

    start = perf_counter()
    assert client.get("/faculty/dashboard", headers=auth(faculty)).status_code == 200
    consolidated_ms = (perf_counter() - start) * 1000
    print(f"dashboard benchmark: n_plus_one={n_plus_one_ms:.2f}ms consolidated={consolidated_ms:.2f}ms")
    assert n_plus_one_ms > 0 and consolidated_ms > 0
