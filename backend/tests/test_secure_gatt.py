import base64
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.security import unb64url


def _login(client: TestClient, user_id: str) -> str:
    return client.post('/auth/demo-login', json={'user_id': user_id}).json()['access_token']


def test_secure_gatt_challenge_signature_is_bound_and_one_time(tmp_path: Path):
    app = create_app(Settings(
        APP_ENV='development', DATABASE_URL=f'sqlite:///{tmp_path / "secure.db"}',
        SECRET_KEY='test-secret', BLE_VERIFICATION_MODE='secure_gatt', AUTO_CREATE_DB=True,
        QR_TTL_SECONDS=30, SESSION_TTL_SECONDS=3600,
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
