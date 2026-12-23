"""Verify the form contract and complete setup on isolated databases."""
import json
from datetime import date
from pathlib import Path

from fastapi.testclient import TestClient
from sqlalchemy import select, func
from app.config import Settings
from app.main import create_app, seed_demo_users
from app.models import AuditLog, AttendanceRecord
from .test_academics import setup_academics
from .test_api import auth
from .test_postgres import postgres_url  # noqa: F401


def check_setup(client):
    admin, day, offering, faculty, _, _ = setup_academics(client)
    fixture = json.loads((Path(__file__).resolve().parents[2] / 'test/fixtures/academic_forms.json').read_text())
    schema = client.get('/academics/manage-schema', headers=auth(admin)).json()
    assert schema == fixture['schema']
    timetable = dict(offering_id=offering, faculty_id=faculty, weekday=date.fromisoformat(day).weekday(),
                     one_date=None, starts_at='10:00:00', ends_at='11:00:00', room='Lab',
                     starts_on=day, ends_on='2099-12-31', active=True)
    saved = client.post('/academics/manage/timetables', headers=auth(admin), json=timetable)
    assert saved.status_code == 201, saved.text
    for kind in schema:
        response = client.get('/academics/manage/' + kind, headers=auth(admin))
        assert response.status_code == 200 and response.json(), kind
    departments = client.get('/academics/manage/departments', headers=auth(admin)).json()
    existing = departments[0]
    duplicate = {key: value for key, value in existing.items() if key != 'id'}
    assert client.post('/academics/manage/departments', headers=auth(admin), json=duplicate).status_code == 409
    assert client.post('/academics/manage/timetables', headers=auth(admin), json=timetable).status_code == 409
    assert client.patch('/academics/manage/departments/' + existing['id'], headers=auth(admin),
                        json={'name': 'Updated department'}).status_code == 200
    with client.app.state.session_factory() as db:
        assert db.scalar(select(func.count()).select_from(AttendanceRecord)) == 0
        # Rejected duplicate attempts must not append a creation audit event.
        assert db.scalar(select(func.count()).select_from(AuditLog).where(
            AuditLog.action == 'ACADEMIC_CREATE', AuditLog.result == 'departments')) == 1


def test_complete_sqlite_form_setup(client):
    check_setup(client)


def test_complete_postgres_form_setup(postgres_url):
    app = create_app(Settings(APP_ENV='development', DATABASE_URL=postgres_url, SECRET_KEY='test-secret',
                              AUTO_CREATE_DB=False, ALLOW_DEMO_LOGIN=True, BLE_VERIFICATION_MODE='prototype'))
    with app.state.session_factory() as db:
        seed_demo_users(db)
    try:
        with TestClient(app) as client:
            check_setup(client)
    finally:
        app.state.engine.dispose()
