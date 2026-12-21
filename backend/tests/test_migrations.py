from datetime import datetime, timezone
import os
from pathlib import Path
import subprocess
import sys

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, inspect, text

from app.config import Settings
from app.main import create_app


ROOT = Path(__file__).resolve().parents[2]
ALEMBIC_INI = ROOT / "backend" / "alembic.ini"


def _upgrade(database_url: str, revision: str, monkeypatch) -> None:
    # env.py intentionally gives an explicit environment URL precedence over
    # the static ini URL, matching normal development startup.
    monkeypatch.setenv("DATABASE_URL", database_url)
    result = subprocess.run(
        [sys.executable, "-m", "alembic", "-c", str(ALEMBIC_INI), "upgrade", revision],
        cwd=ROOT,
        env=os.environ.copy(),
        capture_output=True,
        text=True,
    )
    assert result.returncode == 0, f"Alembic failed:\nSTDOUT:\n{result.stdout}\nSTDERR:\n{result.stderr}"


def _sqlite_url(path: Path) -> str:
    return f"sqlite:///{path}"


def _assert_secure_schema(engine) -> None:
    inspector = inspect(engine)
    user_columns = {column["name"] for column in inspector.get_columns("users")}
    assert user_columns >= {
        "username", "email", "password_hash", "created_at", "updated_at",
        "failed_login_attempts", "locked_until",
    }
    assert {"refresh_tokens", "revoked_access_tokens", "login_attempts"} <= set(inspector.get_table_names())
    challenge_columns = {column["name"]: column for column in inspector.get_columns("proximity_challenges")}
    assert challenge_columns["nonce"]["nullable"] is False
    assert challenge_columns["qr_token_digest"]["nullable"] is False
    assert challenge_columns["protocol_version"]["nullable"] is False
    assert {column["name"] for column in inspector.get_columns("attendance_sessions")} >= {
        "faculty_public_key", "gatt_key_registered_at"
    }
    foreign_keys = inspector.get_foreign_keys("proximity_challenges")
    assert {foreign_key["referred_table"] for foreign_key in foreign_keys} == {"attendance_sessions", "users"}


def test_fresh_database_migrates_zero_to_head_and_backend_starts(tmp_path: Path, monkeypatch):
    database_url = _sqlite_url(tmp_path / "fresh.db")
    _upgrade(database_url, "head", monkeypatch)
    engine = create_engine(database_url)
    try:
        _assert_secure_schema(engine)
        app = create_app(Settings(
            APP_ENV="development", DATABASE_URL=database_url,
            SECRET_KEY="migration-test-secret", AUTO_CREATE_DB=False,
            BLE_VERIFICATION_MODE="secure_gatt",
        ))
        with TestClient(app) as client:
            assert client.get("/health").status_code == 200
        with app.state.session_factory() as db:
            assert db.execute(text("SELECT version_num FROM alembic_version")).scalar_one() == "0003_real_authentication"
    finally:
        engine.dispose()


def test_upgrade_preserves_existing_attendance_and_constraints(tmp_path: Path, monkeypatch):
    database_url = _sqlite_url(tmp_path / "existing.db")
    _upgrade(database_url, "0001_initial", monkeypatch)
    engine = create_engine(database_url)
    with engine.begin() as connection:
        connection.execute(text("INSERT INTO users (id, name, role, active) VALUES ('faculty-1', 'Faculty', 'faculty', 1), ('student-1', 'Student', 'student', 1)"))
        now = datetime.now(timezone.utc).replace(tzinfo=None)
        connection.execute(text("INSERT INTO attendance_sessions (id, subject, faculty_id, nonce, ble_id, opened_at, expires_at) VALUES ('sess-1', 'Math', 'faculty-1', 'old-nonce', 'ble-1', :now, :now)"), {"now": now})
        connection.execute(text("INSERT INTO attendance_records (session_id, student_id, method, marked_at) VALUES ('sess-1', 'student-1', 'FACULTY_CODE', :now)"), {"now": now})
        connection.execute(text("INSERT INTO audit_logs (actor_id, action, target, result, created_at) VALUES ('faculty-1', 'TEST', 'sess-1', 'OK', :now)"), {"now": now})
    _upgrade(database_url, "head", monkeypatch)
    with engine.connect() as connection:
        assert connection.execute(text("SELECT COUNT(*) FROM users")).scalar_one() == 2
        assert connection.execute(text("SELECT COUNT(*) FROM attendance_sessions")).scalar_one() == 1
        assert connection.execute(text("SELECT COUNT(*) FROM attendance_records")).scalar_one() == 1
        assert connection.execute(text("SELECT COUNT(*) FROM audit_logs")).scalar_one() == 1
    _assert_secure_schema(engine)
    assert any(item["name"] == "uq_attendance_session_student" for item in inspect(engine).get_unique_constraints("attendance_records"))
    engine.dispose()


def test_recovery_from_partially_applied_secure_migration(tmp_path: Path, monkeypatch):
    database_url = _sqlite_url(tmp_path / "partial.db")
    _upgrade(database_url, "0001_initial", monkeypatch)
    engine = create_engine(database_url)
    with engine.begin() as connection:
        connection.execute(text("INSERT INTO users (id, name, role, active) VALUES ('faculty-1', 'Faculty', 'faculty', 1), ('student-1', 'Student', 'student', 1)"))
        now = datetime.now(timezone.utc).replace(tzinfo=None)
        connection.execute(text("INSERT INTO attendance_sessions (id, subject, faculty_id, nonce, ble_id, opened_at, expires_at) VALUES ('sess-1', 'Math', 'faculty-1', 'old-nonce', 'ble-1', :now, :now)"), {"now": now})
        connection.execute(text("INSERT INTO proximity_challenges (id, session_id, student_id, challenge_digest, issued_at, expires_at) VALUES ('challenge-1', 'sess-1', 'student-1', 'old-digest', :now, :now)"), {"now": now})
        # Simulate SQLite having persisted all ADD COLUMN statements before
        # the old migration failed at ALTER COLUMN.
        connection.execute(text("ALTER TABLE attendance_sessions ADD COLUMN faculty_public_key VARCHAR(200)"))
        connection.execute(text("ALTER TABLE attendance_sessions ADD COLUMN gatt_key_registered_at DATETIME"))
        connection.execute(text("ALTER TABLE proximity_challenges ADD COLUMN nonce VARCHAR(128)"))
        connection.execute(text("ALTER TABLE proximity_challenges ADD COLUMN qr_token_digest VARCHAR(128)"))
        connection.execute(text("ALTER TABLE proximity_challenges ADD COLUMN protocol_version INTEGER"))
    _upgrade(database_url, "head", monkeypatch)
    with engine.connect() as connection:
        row = connection.execute(text("SELECT nonce, qr_token_digest, protocol_version FROM proximity_challenges WHERE id='challenge-1'")).one()
        assert row == ("old-digest", "old-digest", 1)
        assert connection.execute(text("SELECT COUNT(*) FROM attendance_sessions")).scalar_one() == 1
        assert connection.execute(text("SELECT version_num FROM alembic_version")).scalar_one() == "0003_real_authentication"
    _assert_secure_schema(engine)
    engine.dispose()

