# Phase 5.3 — Student dashboard and UI improvements

Phase 5.3 adds a backend-backed student overview and improves attendance history
and QR readability while preserving authentication, BLE, secure GATT, fallback,
faculty sessions and role navigation.

## Implementation

`GET /attendance/dashboard` is authenticated and restricted to students. It
returns the authenticated student's name, records, distinct attended session
count, distinct sessions in the current week, and subject counts. The response
does not include QR tokens, BLE identifiers or key material. Week boundaries are
Monday 00:00 through the current instant in UTC. Records are returned newest
first using their UTC `marked_at` values.

The student Home destination now shows the authenticated name, a Mark Attendance
action, session totals, this-week totals, subject counts and recent records. The
shell owns pull-to-refresh so the dashboard does not create a nested scroll view.
The refresh indicator reloads the dashboard endpoint and the dashboard reports
the last successful refresh time.

Student Attendance History now supports newest-first records, subject filtering,
date filtering, refresh, retry, empty states and readable method labels:

- `QR+BLE_GATT_ED25519` → Secure BLE
- `QR+BLE_DISCOVERY_PROTOTYPE` → BLE Prototype
- `FACULTY_CODE` → Faculty Approved

Faculty QR rendering uses a solid white container with padding, black square QR
modules and eyes, and medium error correction. Dynamic token refresh and token
expiry remain backend-controlled.

## Validation

The Phase 5.3 test suite covers student authorization and data isolation,
distinct and weekly summary calculations, empty dashboards, dashboard rendering,
history filtering and method labels, dark-theme history rendering, QR rendering,
and the existing authentication, navigation, BLE lifecycle, secure GATT and
migration tests.

Run from PowerShell:

```powershell
Set-Location D:\projects\smart_attendance_mobile
backend\.venv\Scripts\python.exe -m pytest backend/tests -q
flutter analyze
flutter test --reporter expanded
```

No database migration or dependency update is required. The dashboard reads the
existing attendance tables and preserves all records.

## Physical acceptance testing

1. Start the existing backend with `python -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000` and configure both development APKs with the PC LAN URL.
2. Sign in as a student and confirm the Home screen name and counts match the
   backend records. Pull down on Home and confirm the refresh completes.
3. Complete one secure GATT attendance and return to Home. Pull to refresh and
   confirm the total, subject count and recent method update.
4. Complete a faculty-approved fallback on a separate phone. Refresh Home and
   confirm the fallback record appears as Faculty Approved.
5. Open Attendance History, filter by subject, select a date, clear the filter,
   and confirm records and readable method labels remain correct.
6. On the faculty phone display the dynamic QR in light mode and dark mode.
   Scan it from the student phone at normal brightness and confirm the white
   quiet zone and black modules remain readable.
7. With a faculty session advertising, background and resume the faculty app,
   then verify a fresh QR from the student phone. Confirm the resulting record
   persists after another dashboard refresh.

Physical testing must use two Android phones; no USB-connected Flutter device is
required. Phase 5.3 is not considered physically accepted until these checks
are performed on the generated APK.
