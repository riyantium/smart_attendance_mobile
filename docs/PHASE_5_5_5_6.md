# Combined Phase 5.5/5.6 — History, reliability and integration

## Completed in this milestone

- Corrected student dashboard actions: **Mark Attendance** opens the student
  verification screen and **View All Attendance** opens Attendance History.
- Added student history search, date filtering, verification-method filtering,
  newest/oldest sorting, clear-all, counts, readable method labels and stale
  data/offline indicators.
- Added faculty session search, status filtering, sorting, stable session
  selection and attendance filtering by student and verification method. Faculty
  records include student names and remain read-only.
- Added bounded backend filters and pagination parameters for faculty sessions
  and student attendance. Existing response shapes remain list-compatible.
- Added a student attendance-status endpoint used before verification to detect
  already-recorded attendance and prevent stale verification attempts.
- Preserved last successful dashboard and history data during temporary network
  failures. Cached data is read-only; attendance verification still requires the
  server and active authentication.

## Root causes and fixes

### Reversed student navigation

The dashboard constructor callbacks were semantically correct in the shell, but
the two dashboard buttons invoked the opposite callbacks. The button bindings
now match their labels, and the navigation regression test asserts the actual
screen content rather than only a selected index.

### Unexpected logout after fallback approval

The stale QR referenced a closed previous session. QR decoding failures were
returned as HTTP 401, and the mobile client treated every 401 from a business
endpoint as an authentication failure. The backend now returns structured,
non-authentication errors for invalid/expired QR and closed/expired sessions.
The client refreshes and clears credentials only for responses explicitly marked
`AUTH_*`. Successful attendance also clears QR/BLE verification state and
refreshes the student dashboard.

### Offline data disappearing

Screens previously rendered only the current FutureBuilder result. A failed
refresh therefore replaced the visible data with an error screen. Dashboard,
student history and faculty records now retain the last successful data and show
an offline/stale indicator with retry available.

## API changes

Optional query parameters were added to `GET /sessions` and `GET /attendance/my`:
`search`, `status` (sessions), `method`, `from_ts`, `to_ts`, `sort` and bounded
`limit`/`offset`. `GET /attendance/status/{session_id}` reports whether the
authenticated student is already marked for that session. Faculty attendance
records now include `student_name`; authorization and faculty ownership checks
are unchanged.

## Performance and request strategy

The Phase 5.4 local comparison remains the baseline: the former 20-request
pattern measured 261.21 ms and the consolidated dashboard request measured
27.15 ms. This milestone preserves the consolidated endpoint and client
single-flight dashboard futures. Polling remains one owner per active faculty
session, is bounded to approximately five seconds, and is cancelled on page,
lifecycle, session and logout transitions. No Redis, WebSocket or paid service
was introduced.

## Testing and migration

No schema migration or dependency update is required. Existing migration and
database records are preserved. Run:

```powershell
backend\.venv\Scripts\python.exe -m pytest backend\tests -q
flutter analyze
flutter test
```

The tests cover role/ownership boundaries, filters, session closure, secure
GATT, fallback approval, duplicate prevention, migrations, navigation, token
restoration and theme rendering. Physical BLE success is not inferred from
automated tests.

## Limitations and Phase 6 readiness

- History filtering is read-only and does not calculate attendance percentages,
  absences or eligibility because enrollment and scheduled-session data are not
  part of this application yet.
- Offline mode does not permit QR, BLE or fallback verification.
- Polling is not push delivery; a short delay is expected.
- Secure GATT remains subject to relay attacks and does not prove an exact
  classroom boundary.
- HTTPS, production secret provisioning, PostgreSQL deployment, backups,
  observability and operational recovery remain deployment tasks for Phase 6.

## Targeted physical acceptance checklist

1. On one student phone, tap both dashboard actions and confirm the two correct
   screens open.
2. With one faculty session, complete secure attendance and confirm the student
   dashboard/history update while faculty live counts continue updating.
3. Submit a fallback request, approve it on the faculty phone, then refresh the
   student dashboard. Confirm attendance is shown and no logout occurs.
4. Attempting Verify with the old QR must show an attendance/session error, not
   log the student out.
5. Disable connectivity after loading dashboards/history; confirm stale data and
   an offline indicator remain visible, then restore connectivity and retry.
6. Navigate while faculty BLE advertising and secure GATT are active; close the
   session and confirm advertising stops.
7. Verify database counts and foreign-key integrity after the combined scenario.
