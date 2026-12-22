from pathlib import Path

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import create_engine, func, select
from fastapi.testclient import TestClient

from app.config import Settings
from app.db import Base, create_database
from app.migrate_sqlite import backup_database, source_engine, transfer
from app.models import AttendanceRecord, AttendanceSession, AuditLog, User
from app.main import seed_demo_users, utc_now


def upgrade(url, monkeypatch):
    monkeypatch.setenv("DATABASE_URL", url)
    command.upgrade(Config(str(Path(__file__).resolve().parents[1] / "alembic.ini")), "head")


def test_sqlite_snapshot_import_and_refusal(tmp_path, monkeypatch):
    source_path = tmp_path / "source.db"
    target_path = tmp_path / "target.db"
    upgrade(f"sqlite:///{source_path}", monkeypatch)
    upgrade(f"sqlite:///{target_path}", monkeypatch)
    engine, factory = create_database(Settings(DATABASE_URL=f"sqlite:///{source_path}"), False)
    with factory() as db:
        seed_demo_users(db)
        now = utc_now()
        db.add(AttendanceSession(id="s", faculty_id="faculty-1", subject="Test",
                                 nonce="n", ble_id="b", opened_at=now, expires_at=now))
        db.flush()
        db.add(AttendanceRecord(session_id="s", student_id="student-1", method="FACULTY_CODE", marked_at=now))
        db.add(AuditLog(actor_id="faculty-1", action="TEST", target="s", result="OK", created_at=now))
        db.commit()
    engine.dispose()
    backup = tmp_path / "snapshot.db"
    backup_database(source_path, backup)
    with pytest.raises(FileExistsError):
        backup_database(source_path, backup)
    src = source_engine(backup)
    dst = create_engine(f"sqlite:///{target_path}")
    with src.connect() as source, dst.begin() as target:
        assert transfer(source, target, True)["attendance_records"] == 1
        assert transfer(source, target)["audit_logs"] == 1
    with src.connect() as source, dst.begin() as target:
        with pytest.raises(ValueError, match="contains application data"):
            transfer(source, target)
        assert target.scalar(select(func.count()).select_from(Base.metadata.tables["attendance_records"])) == 1
        assert target.execute(select(AttendanceSession.__table__.c.closed_at)).scalar_one() is not None
        assert target.scalar(select(func.count()).select_from(User)) == 5
    src.dispose()
    dst.dispose()


def test_production_configuration_rejects_unsafe_defaults():
    with pytest.raises(RuntimeError):
        Settings(APP_ENV="production").validate_runtime()
    good = dict(APP_ENV="production", DATABASE_URL="postgresql://u:p@localhost/db?sslmode=require",
                SECRET_KEY="x" * 40, AUTO_CREATE_DB=False, BLE_VERIFICATION_MODE="secure_gatt", CORS_ORIGINS="")
    Settings(**good).validate_runtime()
    for override in ({"ALLOW_DEMO_LOGIN": True}, {"AUTO_CREATE_DB": True},
                     {"BLE_VERIFICATION_MODE": "prototype"}, {"CORS_ORIGINS": "*"},
                     {"DATABASE_URL": "postgresql://u:p@localhost/db"}):
        with pytest.raises(RuntimeError):
            Settings(**(good | override)).validate_runtime()


def test_production_gate_and_https(tmp_path, monkeypatch):
    import app.main as main
    engine, factory = create_database(Settings(DATABASE_URL=f"sqlite:///{tmp_path / 'gate.db'}"), True)
    monkeypatch.setattr(main, "create_database", lambda *_args, **_kwargs: (engine, factory))
    settings = Settings(APP_ENV="production", DATABASE_URL="postgresql://u:p@localhost/db?sslmode=require",
                        SECRET_KEY="test-only-" * 5, AUTO_CREATE_DB=False, ALLOW_DEMO_LOGIN=False,
                        BLE_VERIFICATION_MODE="secure_gatt", CORS_ORIGINS="", CREDENTIALS_ROTATED=False)
    with TestClient(main.create_app(settings), base_url="https://example.test") as client:
        assert client.get("/health").json()["ready"] is False
        assert client.post("/auth/login", json={"identifier": "x", "password": "password"}).status_code == 503
        assert client.get("http://example.test/auth/me").status_code == 400
    engine.dispose()
