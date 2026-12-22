# Navigation and session restoration

BackendConfig persists and validates the development backend before restoration.
Release uses the compile-time HTTPS BACKEND_URL. ApiClient stores each token
pair together under a normalized backend-specific key. Legacy unbound Phase 5.1
tokens are not imported: sign in once after upgrading. Network errors preserve
credentials; definitive authentication failure clears them. Redirects carrying
authentication are disabled. Refresh requests are serialized within the client.

Role destinations are defined in role_navigation.dart from the server-returned
role. The existing AttendanceHome state owns BLE and the active faculty session
across navigation; tab selection does not invoke BLE cleanup. RecordPage provides
loading, retry and empty states for student history, historical session records and
the admin account list. Account editing remains through the administrator API.

## Application structure

- `main.dart`: app entry point and Material 3 light/dark themes.
- `app/attendance_shell.dart`: authenticated role navigation, initialization and
  active attendance orchestration; owns the BLE service across screen changes.
- `features/auth/login_screen.dart`: sign-in controls.
- `features/student/`: attendance verification controls and camera QR route.
- `features/faculty/`: live session controls and historical records selector.
- `features/admin/users_screen.dart`: read-only accounts; management remains in
  the existing administrator API until a later phase.
- `shared/`: profile/logout and reusable record loading/error/empty presentation.
- `api_client.dart`, `backend_config.dart`, `role_navigation.dart`: API/session
  storage, configuration and backend-role destination definitions.
- Existing `ble_service.dart`, `secure_gatt.dart` and `diagnostics_page.dart`
  retain their working transport, verification and development diagnostics.

Screen navigation does not recreate or dispose the BLE owner. Pause stops scans
but preserves advertising; detach, logout and explicit session closure clean up.
Disposal detaches UI callbacks before BLE cleanup. Starting a session is guarded
against repeated taps. Authentication restoration does not automatically reopen
a faculty radio session after process termination; history remains accessible.

## API compatibility

New authenticated `GET /sessions` returns only the caller's own sessions for
faculty/admin, newest first. Each row contains `session_id`, `subject`, epoch
`opened_at`, `expires_at`, nullable `closed_at`, and `status` (active/closed/expired).
Students receive 403; unauthenticated callers receive 401. No nonce, QR token or
key material is returned. Listing is read-only, including expired sessions.
Selecting a row calls the existing owner-authorized `GET /attendance/{session_id}`.
The historical selector does not replace the live faculty session or BLE UUID.
No existing endpoint contract or migration changes are required.

## Local validation and backend startup (PowerShell)

Use the existing Python 3.13 environment and existing `backend/.env` and database.
Do not recopy `.env.example` over the configured environment. Confirm
`BLE_VERIFICATION_MODE=secure_gatt` and use real accounts for acceptance testing.

```powershell
Set-Location D:\projects\smart_attendance_mobile
git switch ble-v2
git pull --ff-only origin ble-v2
backend\.venv\Scripts\python.exe -m pytest backend/tests -q
flutter analyze
flutter test --reporter expanded
backend\.venv\Scripts\python.exe -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

No migration is introduced by Phase 5.2. The automated migration tests use
temporary databases, never the configured attendance database. Obtain the PC's
LAN IPv4 address with `Get-NetIPConfiguration` in a second PowerShell window.
Use `http://<PC-LAN-IPv4>:8000` on both phones on the same trusted Wi-Fi network.
Check `http://<PC-LAN-IPv4>:8000/health` from a phone browser; permit TCP 8000 on
the PC's private network if necessary. Use the single development APK artifact
from the successful Build Android APK run; no USB or `flutter run` is needed.

## Physical acceptance testing (pending)

1. Open development settings and save the LAN backend URL. Sign in normally.
2. Restart the app and confirm the saved URL and authenticated role are restored.
3. Disable networking, restart, and confirm retry preserves the saved session.
4. Restore networking and retry. Repeat after access-token expiry.
5. Switch backend and verify credentials from the original backend are not sent.
6. Log out, restart, and confirm the login screen remains visible.
7. Verify each role sees only its destinations. Open history/account lists and
   check loading, empty and error states, including light and dark appearance.
8. On the faculty phone open Attendance Sessions, enter a subject and tap
   Start + advertise BLE once. Open Home, Profile and Attendance Records, then
   return to Attendance Sessions. The same live session and QR remain and
   Advertising stays true. Do not run standalone diagnostics during attendance.
9. On the student phone open Mark Attendance, scan the faculty QR and tap Verify
   attendance while nearby with Bluetooth/Nearby-device permissions enabled.
   Confirm secure GATT attendance succeeds; repeat to confirm duplicate rejection.
10. Open student Attendance History and faculty Attendance Records. Select that
    session and confirm the actual student/method/time. Close the session on
    the faculty phone, start a differently named session, then select the old
    session in Attendance Records: its records must remain visible. Returning
    to Attendance Sessions must still show the new live session and advertising.
11. Test faculty fallback generation for the existing Student 1 test account,
    student submission on the other phone, and faculty approval/rejection with
    appropriate fresh sessions. Existing fallback UI scope is unchanged.
12. While a session is advertising, navigate through all tabs and briefly
    background/resume the app. Confirm the student can still verify a fresh QR.
    Disable faculty Bluetooth and confirm readiness is invalidated. Close the
    session or log out and confirm advertising stops. Do not treat process
    termination/background survival on every Android vendor as guaranteed.

Automated coverage includes all three role shells, configuration-before-auth
ordering, token isolation/restoration/rotation/offline behavior/logout, historical
selection and empty records, navigation/pause preserving advertising and secure
readiness, and close/logout stopping it. BLE is faked only at the hardware
boundary in widget tests; radio behavior still requires the two-phone checks.

No database migration is required. Existing users, passwords and attendance
records are unchanged. No physical testing has been performed for this phase.
