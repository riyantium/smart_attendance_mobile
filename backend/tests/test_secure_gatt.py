import base64
from datetime import timedelta
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.security import unb64url
from app.models import AttendanceRecord, ProximityChallenge


def _login(client: TestClient, user_id: str) -> str:
    return client.post('/auth/demo-login', json={'user_id': user_id}).json()['access_token']


def test_secure_gatt_challenge_signature_is_bound_and_one_time(tmp_path: Path):
    app = create_app(Settings(
        APP_ENV='development', DATABASE_URL=f'sqlite:///{tmp_path / "secure.db"}',
        SECRET_KEY='test-secret', BLE_VERIFICATION_MODE='secure_gatt', AUTO_CREATE_DB=True,
        QR_TTL_SECONDS=30, SESSION_TTL_SECONDS=3600, ALLOW_DEMO_LOGIN=True,
    ))
    with TestClient(app) as client:
        faculty = _login(client, 'faculty-1')
        student = _login(client, 'student-1')
        session_response = client.post('/sessions/start', headers={'Authorization': f'Bearer {faculty}'}, json={'subject': 'Networks'})
        session = session_response.json()
        key = Ed25519PrivateKey.generate()
        public_key = base64.urlsafe_b64encode(key.public_key().public_bytes_raw()).rstrip(b'=').decode()
        assert client.post(
            f"/sessions/{session['session_id']}/gatt-key",
            headers={'Authorization': f'Bearer {faculty}'},
            json={'algorithm': 'Ed25519', 'public_key': public_key},
        ).status_code == 200
        qr = client.get(f"/sessions/{session['session_id']}/qr", headers={'Authorization': f'Bearer {faculty}'}).json()['qr_token']
        challenge = client.post(
            f"/sessions/{session['session_id']}/proximity-challenges",
            headers={'Authorization': f'Bearer {student}'}, json={'qr_token': qr},
        ).json()
        proof = key.sign(unb64url(challenge['challenge']))
        body = {'qr_token': qr, 'ble_id': session['ble_id'], 'ble_challenge': 'server-issued-challenge',
                'challenge_id': challenge['challenge_id'],
                'ble_signature': base64.urlsafe_b64encode(proof).rstrip(b'=').decode(),
                'protocol_version': 1}
        verified = client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body)
        assert verified.status_code == 200, verified.text
        assert verified.json()['method'] == 'QR+BLE_GATT_ED25519'
        duplicate = client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body)
        assert duplicate.status_code == 409

        challenge2 = client.post(
            f"/sessions/{session['session_id']}/proximity-challenges",
            headers={'Authorization': f'Bearer {student}'}, json={'qr_token': qr},
        ).json()
        bad = dict(body, challenge_id=challenge2['challenge_id'], ble_signature=body['ble_signature'])
        assert client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=bad).status_code == 400


def _secure_app(tmp_path: Path, **overrides):
    values = dict(
        APP_ENV='development', DATABASE_URL=f'sqlite:///{tmp_path / "secure-extra.db"}',
        SECRET_KEY='test-secret', BLE_VERIFICATION_MODE='secure_gatt', AUTO_CREATE_DB=True,
        QR_TTL_SECONDS=30, SESSION_TTL_SECONDS=3600, ALLOW_DEMO_LOGIN=True,
    )
    values.update(overrides)
    return create_app(Settings(**values))


def _secure_setup(client: TestClient, register_key: bool = True):
    faculty = _login(client, 'faculty-1')
    student = _login(client, 'student-1')
    session = client.post('/sessions/start', headers={'Authorization': f'Bearer {faculty}'}, json={'subject': 'Security'}).json()
    key = Ed25519PrivateKey.generate()
    public_key = base64.urlsafe_b64encode(key.public_key().public_bytes_raw()).rstrip(b'=').decode()
    if register_key:
        assert client.post(
            f"/sessions/{session['session_id']}/gatt-key",
            headers={'Authorization': f'Bearer {faculty}'},
            json={'algorithm': 'Ed25519', 'public_key': public_key},
        ).status_code == 200
    qr = client.get(f"/sessions/{session['session_id']}/qr", headers={'Authorization': f'Bearer {faculty}'}).json()['qr_token']
    return faculty, student, session, key, qr


def _proof(session, student, key, qr, client):
    challenge = client.post(
        f"/sessions/{session['session_id']}/proximity-challenges",
        headers={'Authorization': f'Bearer {student}'}, json={'qr_token': qr},
    ).json()
    proof = key.sign(unb64url(challenge['challenge']))
    body = {
        'qr_token': qr, 'ble_id': session['ble_id'], 'ble_challenge': 'server-issued-challenge',
        'challenge_id': challenge['challenge_id'],
        'ble_signature': base64.urlsafe_b64encode(proof).rstrip(b'=').decode(),
        'protocol_version': 1,
    }
    return challenge, body


def test_expired_challenge_and_reused_challenge_are_rejected_independently(tmp_path: Path):
    with TestClient(_secure_app(tmp_path)) as client:
        faculty, student, session, key, qr = _secure_setup(client)
        challenge, body = _proof(session, student, key, qr, client)
        with client.app.state.session_factory() as db:
            row = db.get(ProximityChallenge, challenge['challenge_id'])
            row.expires_at = row.issued_at - timedelta(seconds=1)
            db.commit()
        assert client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body).status_code == 409

        challenge, body = _proof(session, student, key, qr, client)
        first = client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body)
        assert first.status_code == 200
        with client.app.state.session_factory() as db:
            db.query(AttendanceRecord).filter_by(session_id=session['session_id'], student_id='student-1').delete()
            db.commit()
        reused = client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body)
        assert reused.status_code == 409


def test_secure_gatt_rejects_wrong_student_session_qr_and_missing_key(tmp_path: Path):
    with TestClient(_secure_app(tmp_path)) as client:
        faculty, student, session, key, qr = _secure_setup(client)
        challenge, body = _proof(session, student, key, qr, client)
        other_student = _login(client, 'student-2')
        assert client.post('/attendance/verify', headers={'Authorization': f'Bearer {other_student}'}, json=body).status_code == 400

        assert client.post(f"/sessions/{session['session_id']}/close", headers={'Authorization': f'Bearer {faculty}'}).status_code == 200
        session2 = client.post('/sessions/start', headers={'Authorization': f'Bearer {faculty}'}, json={'subject': 'Other'}).json()
        assert client.post(
            f"/sessions/{session2['session_id']}/gatt-key", headers={'Authorization': f'Bearer {faculty}'},
            json={'algorithm': 'Ed25519', 'public_key': base64.urlsafe_b64encode(key.public_key().public_bytes_raw()).rstrip(b'=').decode()},
        ).status_code == 200
        qr2 = client.get(f"/sessions/{session2['session_id']}/qr", headers={'Authorization': f'Bearer {faculty}'}).json()['qr_token']
        mismatched = dict(body, qr_token=qr2, ble_id=session2['ble_id'])
        assert client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=mismatched).status_code == 400

        session3 = None
        assert client.post('/sessions/close', headers={'Authorization': f'Bearer {faculty}'}).status_code == 404
        assert client.post(
            f"/sessions/{session2['session_id']}/close", headers={'Authorization': f'Bearer {faculty}'}
        ).status_code == 200
        session3 = client.post('/sessions/start', headers={'Authorization': f'Bearer {faculty}'}, json={'subject': 'No key'}).json()
        qr3 = client.get(f"/sessions/{session3['session_id']}/qr", headers={'Authorization': f'Bearer {faculty}'}).json()['qr_token']
        assert client.post(
            f"/sessions/{session3['session_id']}/proximity-challenges", headers={'Authorization': f'Bearer {student}'}, json={'qr_token': qr3}
        ).status_code == 409


def test_secure_mode_rejects_prototype_only_and_key_registration_is_role_protected(tmp_path: Path):
    with TestClient(_secure_app(tmp_path)) as client:
        faculty, student, session, _, qr = _secure_setup(client, register_key=False)
        assert client.post(
            f"/sessions/{session['session_id']}/gatt-key", headers={'Authorization': f'Bearer {student}'},
            json={'algorithm': 'Ed25519', 'public_key': 'invalid'},
        ).status_code == 403
        prototype = {'qr_token': qr, 'ble_id': session['ble_id'], 'ble_challenge': 'development-placeholder-1234'}
        assert client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=prototype).status_code == 400


def test_concurrent_secure_verification_allows_only_one_attendance(tmp_path: Path):
    with TestClient(_secure_app(tmp_path)) as client:
        faculty, student, session, key, qr = _secure_setup(client)
        _, body = _proof(session, student, key, qr, client)

        def verify():
            response = client.post('/attendance/verify', headers={'Authorization': f'Bearer {student}'}, json=body)
            return response.status_code

        with ThreadPoolExecutor(max_workers=2) as pool:
            statuses = list(pool.map(lambda _: verify(), range(2)))
        assert sorted(statuses) == [200, 409]

