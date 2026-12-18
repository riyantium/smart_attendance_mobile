# Secure BLE GATT verification (Phase 4)

The backend supports two explicit modes through `BLE_VERIFICATION_MODE`:

- `prototype`: QR plus BLE service discovery. This is development-only and does not prove that the phone is physically near the faculty phone.
- `secure_gatt`: a server-issued, QR-bound, one-time challenge is sent over a framed GATT write. The faculty phone signs the exact challenge with an Ed25519 private key held in Android Keystore-backed secure storage. The backend verifies the registered public key, expiry, QR binding and one-time use.

There is no downgrade: secure mode rejects discovery-only requests. The private key is never placed in the QR code, advertisement, API request or diagnostic log. The BLE service UUID remains the session identifier; the short advertising name is only a display hint.

## Local secure-mode test

In PowerShell from the repository root:

```powershell
Copy-Item backend\.env.example backend\.env
py -3.13 -m venv backend\.venv
backend\.venv\Scripts\Activate.ps1
$env:BLE_VERIFICATION_MODE = "secure_gatt"
$env:AUTO_CREATE_DB = "true"
python -m pip install -r backend\requirements.txt
python -m alembic -c backend\alembic.ini upgrade head
python -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

Set the mobile app API URL to `http://<PC-LAN-IP>:8000` on both phones. Log in as `faculty-1` on the faculty phone and `student-1` on the student phone. Start a session on the faculty phone, scan its QR on the student phone, then run the secure verification flow. Phones must be on the same reachable LAN; USB-connected Flutter devices are not required.

The current automated coverage uses generated Ed25519 keys and a FastAPI test client. Physical secure-GATT verification has not been claimed until this exact build is exercised on two phones.

## Remaining limitations

Demo login is intentionally not production authentication. The faculty key is device-local and registration is currently session-scoped. Android permissions, adapter state, connection timeouts and GATT implementation differences still require field testing. A future phase should add institutional identity, key rotation/revocation, rate limiting, TLS enforcement, device attestation and server-issued GATT challenge-response policy suitable for production. Secure GATT reduces proxy risk by requiring a live signing exchange, but it is not a complete anti-relay guarantee against a sophisticated relay or compromised device.
