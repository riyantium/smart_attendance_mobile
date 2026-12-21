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
loading, retry and empty states for student history, current session records and
the admin account list. Account editing remains through the administrator API.
Faculty records currently require the locally active session; historical faculty
session selection is not yet provided. Attendance orchestration remains in
main.dart and can be extracted further without changing BLE transport.

## Physical acceptance testing (pending)

1. Open development settings and save the LAN backend URL. Sign in normally.
2. Restart the app and confirm the saved URL and authenticated role are restored.
3. Disable networking, restart, and confirm retry preserves the saved session.
4. Restore networking and retry. Repeat after access-token expiry.
5. Switch backend and verify credentials from the original backend are not sent.
6. Log out, restart, and confirm the login screen remains visible.
7. Verify each role sees only its destinations. Open history/account lists and
   check loading, empty and error states, including light and dark appearance.
8. With two phones available, start a faculty session, change tabs, return and
   complete secure GATT attendance. Repeat fallback approval/rejection and close.

No database migration is required. Existing users, passwords and attendance
records are unchanged. No physical testing has been performed for this phase.
