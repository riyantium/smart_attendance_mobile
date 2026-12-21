from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app


@pytest.fixture
def client(tmp_path: Path):
    settings = Settings(
        APP_ENV="development",
        DATABASE_URL=f"sqlite:///{tmp_path / 'attendance.db'}",
        SECRET_KEY="test-secret",
        QR_TTL_SECONDS=30,
        SESSION_TTL_SECONDS=3600,
        FALLBACK_TTL_SECONDS=300,
        BLE_VERIFICATION_MODE="prototype",
        AUTO_CREATE_DB=True,
        ALLOW_DEMO_LOGIN=True,
    )
    with TestClient(create_app(settings)) as test_client:
        yield test_client


def login(client: TestClient, user_id: str) -> str:
    response = client.post("/auth/demo-login", json={"user_id": user_id})
    assert response.status_code == 200, response.text
    return response.json()["access_token"]

