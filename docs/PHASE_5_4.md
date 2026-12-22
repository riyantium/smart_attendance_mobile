# Phase 5.4 — Faculty dashboard and performance

## Implemented

- Added the faculty-only `GET /faculty/dashboard` endpoint. It is owner-scoped,
  returns aggregate counts and at most ten recent sessions, and excludes BLE
  identifiers, QR material, nonces and key material.
- Added a faculty dashboard with personalized greeting, session/attendance
  statistics, recent sessions, pending fallback count, retry and quick actions.
- Added a bounded five-second poll while the faculty Attendance Sessions page
  has an active local session. Attendance and pending fallback requests are
  deduplicated, never overlap, and are ignored safely when the session or page
  becomes stale.
- Added close-session and lifecycle cleanup coverage. Navigation, backgrounding,
  logout and account changes do not stop active BLE advertising or secure GATT;
  closing the session does.
- Added client-side dashboard request caching with explicit invalidation after
  attendance, fallback confirmation and session closure. Failed requests do
  not poison the cache.
- Historical faculty sessions remain available through the existing
  owner-scoped session list and attendance endpoints, including authorization
  boundaries.

## Validation

Run from the repository root in Windows PowerShell:

```powershell
backend\.venv\Scripts\python.exe -m pytest backend\tests -q
flutter analyze
flutter test
```

The dashboard benchmark test can be inspected with:

```powershell
backend\.venv\Scripts\python.exe -m pytest backend\tests\test_faculty_dashboard.py -s -q
```

It compares the former client pattern (`GET /sessions` plus one attendance
request per session) with the consolidated dashboard request using 20 temporary
sessions. Values are host-dependent; the printed values are the measured local
result and are not treated as a universal performance claim.

## API compatibility

No existing endpoint or response was removed. The Flutter client retains the
existing session, attendance, QR, BLE and fallback contracts and adds only the
optional `facultyDashboard()` call. Dashboard data is informational; secure
GATT verification, QR binding, replay prevention and backend authorization
remain unchanged.

## Known limitations

- The live dashboard uses polling, not a push channel. A five-second interval is
  intentionally bounded to avoid request storms and stops outside the active
  faculty-session page.
- The backend currently permits one globally open attendance session, as in the
  existing application lifecycle. The UI presents that constraint rather than
  attempting to create parallel sessions.
- BLE proximity remains the existing secure-GATT implementation and does not
  become a cryptographic proof of physical distance. Relay attacks remain an
  explicit limitation.
- No Phase 5.5 features are included.
