from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app, utc_now
from app.models import User
from app.security import hash_password


def _auth(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def auth_client(tmp_path: Path):
    settings = Settings(
        APP_ENV="development",
        DATABASE_URL=f"sqlite:///{tmp_path / 'auth.db'}",
        SECRET_KEY="auth-test-secret",
        AUTO_CREATE_DB=True,
        ALLOW_DEMO_LOGIN=False,
        ACCESS_TOKEN_TTL_SECONDS=60,
        REFRESH_TOKEN_TTL_SECONDS=3600,
        LOGIN_RATE_LIMIT_ATTEMPTS=3,
        LOGIN_RATE_LIMIT_WINDOW_SECONDS=300,
        LOGIN_RATE_LIMIT_BLOCK_SECONDS=60,
    )
    app = create_app(settings)
    now = utc_now()
    with app.state.session_factory() as db:
        db.add_all([
            User(
                id="admin-1", name="Administrator", username="admin", email="admin@example.test",
                role="admin", active=True, password_hash=hash_password("AdminPass123!"),
                created_at=now, updated_at=now, failed_login_attempts=0,
            ),
            User(
                id="faculty-1", name="Faculty", username="faculty", email="faculty@example.test",
                role="faculty", active=True, password_hash=hash_password("FacultyPass123!"),
                created_at=now, updated_at=now, failed_login_attempts=0,
            ),
            User(
                id="student-1", name="Student", username="student", email="student@example.test",
                role="student", active=True, password_hash=hash_password("StudentPass123!"),
                created_at=now, updated_at=now, failed_login_attempts=0,
            ),
            User(
                id="inactive-1", name="Inactive", username="inactive", email="inactive@example.test",
                role="student", active=False, password_hash=hash_password("StudentPass123!"),
                created_at=now, updated_at=now, failed_login_attempts=0,
            ),
        ])
        db.commit()
    with TestClient(app) as client:
        yield client


def test_argon2id_login_by_username_or_email_and_safe_errors(auth_client: TestClient):
    by_username = auth_client.post("/auth/login", json={"identifier": "student", "password": "StudentPass123!"})
    assert by_username.status_code == 200, by_username.text
    assert by_username.json()["user"]["role"] == "student"
    assert by_username.json()["refresh_token"]

    by_email = auth_client.post("/auth/login", json={"identifier": "STUDENT@EXAMPLE.TEST", "password": "StudentPass123!"})
    assert by_email.status_code == 200

    wrong = auth_client.post("/auth/login", json={"identifier": "student", "password": "wrong-pass"})
    inactive = auth_client.post("/auth/login", json={"identifier": "inactive", "password": "StudentPass123!"})
    assert wrong.status_code == inactive.status_code == 401
    assert wrong.json()["detail"] == inactive.json()["detail"] == "Invalid username or password"

    with auth_client.app.state.session_factory() as db:
        stored = db.get(User, "student-1").password_hash
        assert stored and stored.startswith("$argon2id$")
        assert "StudentPass123!" not in stored


def test_refresh_rotation_reuse_revocation_and_logout(auth_client: TestClient):
    login = auth_client.post("/auth/login", json={"identifier": "student", "password": "StudentPass123!"}).json()
    old_refresh = login["refresh_token"]
    old_access = login["access_token"]
    rotated = auth_client.post("/auth/refresh", json={"refresh_token": old_refresh})
    assert rotated.status_code == 200
    new_refresh = rotated.json()["refresh_token"]
    assert new_refresh != old_refresh
    assert auth_client.post("/auth/refresh", json={"refresh_token": old_refresh}).status_code == 401
    assert auth_client.get("/auth/me", headers=_auth(old_access)).status_code == 200

    logged_out = auth_client.post(
        "/auth/logout", headers=_auth(rotated.json()["access_token"]), json={"refresh_token": new_refresh}
    )
    assert logged_out.status_code == 200
    assert auth_client.get("/auth/me", headers=_auth(rotated.json()["access_token"])).status_code == 401
    assert auth_client.post("/auth/refresh", json={"refresh_token": new_refresh}).status_code == 401


def test_rate_limiting_and_demo_login_disabled(auth_client: TestClient):
    for _ in range(2):
        assert auth_client.post("/auth/login", json={"identifier": "student", "password": "bad-pass"}).status_code == 401
    assert auth_client.post("/auth/login", json={"identifier": "student", "password": "bad-pass"}).status_code == 429
    assert auth_client.post("/auth/demo-login", json={"user_id": "student-1"}).status_code == 404


def test_admin_management_and_role_restrictions(auth_client: TestClient):
    admin = auth_client.post("/auth/login", json={"identifier": "admin", "password": "AdminPass123!"}).json()["access_token"]
    student = auth_client.post("/auth/login", json={"identifier": "student", "password": "StudentPass123!"}).json()["access_token"]
    created = auth_client.post(
        "/admin/users",
        headers=_auth(admin),
        json={
            "username": "newstudent",
            "email": "newstudent@example.test",
            "name": "New Student",
            "password": "NewStudent123!",
            "role": "student",
        },
    )
    assert created.status_code == 201, created.text
    assert auth_client.get("/admin/users", headers=_auth(student)).status_code == 403
    assert auth_client.post(
        "/admin/users",
        headers=_auth(student),
        json={"username": "escalate", "name": "No", "password": "NoPass123!", "role": "admin"},
    ).status_code == 403
    assert auth_client.post("/auth/login", json={"identifier": "newstudent", "password": "NewStudent123!"}).status_code == 200


def test_demo_login_requires_explicit_development_flag(tmp_path: Path):
    settings = Settings(
        APP_ENV="development",
        DATABASE_URL=f"sqlite:///{tmp_path / 'demo-disabled.db'}",
        SECRET_KEY="test-secret",
        AUTO_CREATE_DB=True,
        ALLOW_DEMO_LOGIN=False,
    )
    with TestClient(create_app(settings)) as client:
        assert client.post("/auth/demo-login", json={"user_id": "student-1"}).status_code == 404

