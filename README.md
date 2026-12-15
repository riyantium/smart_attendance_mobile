# Smart Attendance Mobile V2

Flutter Android client for signed QR attendance plus session-scoped BLE
discovery. The backend remains the FastAPI service in
`D:\projects\qr_attendance`.

## Workflow

Faculty creates a session and the backend returns a short-lived signed QR and
session BLE UUID. The faculty phone advertises that UUID. A student scans the
QR, discovers only the matching session beacon, and submits the backend
verification. BLE discovery is not cryptographic proof; the current backend
challenge field remains a prototype boundary. If BLE fails, use the explicit
faculty-code fallback. QR-only success is never silent.

## Local setup

```powershell
cd D:\projects\qr_attendance
uvicorn app:app --host 0.0.0.0 --port 8000
cd D:\projects\smart_attendance_mobile
flutter pub get
flutter test
flutter analyze
```

Configure the backend URL in the app. Use `http://10.0.2.2:8000` only for an
Android emulator; physical phones need a reachable LAN/HTTPS URL. Cleartext
HTTP is intended for local development only.

## APK builds

GitHub Actions runs on pushes, pull requests to `main`, and manual dispatch.
It runs analysis/tests, builds a debug APK, and uploads an artifact named
`smart-attendance-ble-v2-<commit>`. Open **Actions → Build Android APK → Run
workflow**, then download the artifact and install it on both phones. The
Android emulator cannot test the Bluetooth radio.

An APK update signed with a different key cannot replace the existing install;
uninstall the old debug build first, which clears its local data.

## Diagnostics and testing

Open **BLE diagnostics** for adapter state, BLE support, advertising/scanning
state, backend reachability, and redacted timestamped logs. Standalone test
mode uses a test UUID/name and never creates attendance records.

Follow [docs/DEVICE_TESTING.md](docs/DEVICE_TESTING.md) for two-phone tests,
and [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) for common failures.
The design and audit are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and
[docs/BLE_AUDIT.md](docs/BLE_AUDIT.md).

## Security and limitations

The backend signs QR tokens, expires them, prevents duplicate attendance with
a database uniqueness constraint, and supports a faculty-approved fallback.
Do not embed signing secrets in the app. RSSI, names, UUIDs, and discovery are
signals only and are vulnerable to relay/rebroadcast attacks. A production
release still needs a server-issued, student/session-bound GATT challenge-
response and HTTPS deployment.
