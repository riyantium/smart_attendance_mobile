"""Opt-in integration test against a disposable database named attendance_test."""
import os
import uuid
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, text
from sqlalchemy.engine import make_url

from app.config import Settings
from app.main import create_app, seed_demo_users
from app.security import hash_password
from app.models import User
from app.models import AttendanceRecord, AttendanceSession, AuditLog
from app.main import utc_now
from app.db import create_database
from app.migrate_sqlite import backup_database, source_engine, transfer
from .test_secure_gatt import _secure_setup, _proof
from .test_api import auth


@pytest.fixture
def postgres_url(monkeypatch):
    raw = os.environ.get("TEST_POSTGRES_URL")
    if not raw:
        pytest.skip("Set TEST_POSTGRES_URL to a disposable attendance_test database")
    url = make_url(Settings(DATABASE_URL=raw).sqlalchemy_url)
    if url.database != "attendance_test":
        pytest.fail("Integration tests require a database named attendance_test")
    schema = "test_" + uuid.uuid4().hex
    engine = create_engine(url, hide_parameters=True)
    with engine.begin() as conn:
        conn.execute(text(f'CREATE SCHEMA "{schema}"'))
    scoped = url.update_query_dict({"options": f"-csearch_path={schema}"}).render_as_string(hide_password=False)
    try:
        monkeypatch.setenv("DATABASE_URL", scoped)
        command.upgrade(Config(str(Path(__file__).resolve().parents[1] / "alembic.ini")), "head")
        yield scoped
    finally:
        with engine.begin() as conn:
            conn.execute(text(f'DROP SCHEMA "{schema}" CASCADE'))
        engine.dispose()


def test_postgres_secure_workflow(postgres_url):
    app = create_app(Settings(APP_ENV="development", DATABASE_URL=postgres_url,
                              SECRET_KEY="test-only-secret", AUTO_CREATE_DB=False,
                              ALLOW_DEMO_LOGIN=True, BLE_VERIFICATION_MODE="secure_gatt"))
    with app.state.session_factory() as db:
        seed_demo_users(db)
        db.get(User, "faculty-1").password_hash = hash_password("test-faculty-password")
        db.commit()
    with TestClient(app) as client:
        login = client.post("/auth/login", json={"identifier": "faculty-1", "password": "test-faculty-password"})
        assert login.status_code == 200, login.text
        assert client.post("/auth/refresh", json={"refresh_token": login.json()["refresh_token"]}).status_code == 200
        faculty, student, session, key, qr = _secure_setup(client)
        _, body = _proof(session, student, key, qr, client)
        def verify(_):
            return client.post("/attendance/verify", headers=auth(student), json=body).status_code
        with ThreadPoolExecutor(max_workers=2) as pool:
            statuses = list(pool.map(verify, range(2)))
        assert sorted(statuses) == [200, 409]
        code = client.post("/faculty-codes", headers=auth(faculty),
                           json={"student_id": "student-2", "session_id": session["session_id"]}).json()
        student2 = client.post("/auth/demo-login", json={"user_id": "student-2"}).json()["access_token"]
        assert client.post("/faculty-codes/submit", headers=auth(student2), json={"code": code["code"]}).status_code == 200
        assert client.post(f"/faculty-codes/{code['code_id']}/confirm", headers=auth(faculty)).status_code == 200
        assert client.get("/faculty/dashboard", headers=auth(faculty)).json()["attendance_records"] == 2
        assert client.get("/sessions?status=active&limit=1", headers=auth(faculty)).status_code == 200
        assert client.get(f"/attendance/{session['session_id']}", headers=auth(student)).status_code == 403
        assert client.post(f"/sessions/{session['session_id']}/close", headers=auth(faculty)).status_code == 200
        assert client.get("/attendance/my", headers=auth(student)).status_code == 200
    app.state.engine.dispose()


def test_postgres_import_integrity_and_sequences(postgres_url, tmp_path, monkeypatch):
    path = tmp_path / "source.db"
    monkeypatch.setenv("DATABASE_URL", f"sqlite:///{path}")
    command.upgrade(Config(str(Path(__file__).resolve().parents[1] / "alembic.ini")), "head")
    engine, factory = create_database(Settings(DATABASE_URL=f"sqlite:///{path}"), False)
    with factory() as db:
        seed_demo_users(db)
        now = utc_now()
        db.add(AttendanceSession(id="s", faculty_id="faculty-1", subject="Test", nonce="n",
                                 ble_id="b", opened_at=now, expires_at=now))
        db.flush()
        db.add(AttendanceRecord(id=42, session_id="s", student_id="student-1", method="FACULTY_CODE", marked_at=now))
        db.add(AuditLog(id=55, actor_id="faculty-1", action="TEST", target="s", result="OK", created_at=now))
        db.commit()
    engine.dispose()
    backup = tmp_path / "snapshot.db"
    backup_database(path, backup)
    src = source_engine(backup)
    dst = create_engine(postgres_url, hide_parameters=True)
    try:
        with src.connect() as source, dst.begin() as target:
            counts = transfer(source, target)
            assert counts["attendance_records"] == 1
            target.execute(AuditLog.__table__.insert().values(actor_id="faculty-1", action="NEXT",
                           target="s", result="OK", created_at=now))
            assert target.execute(AuditLog.__table__.select().order_by(AuditLog.id.desc())).first().id == 56
        with src.connect() as source, dst.begin() as target:
            with pytest.raises(ValueError, match="contains application data"):
                transfer(source, target)
    finally:
        src.dispose()
        dst.dispose()
