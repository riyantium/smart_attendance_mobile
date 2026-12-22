# Faculty session recovery

On login, restoration and app resume the client requests the authenticated
faculty member's active sessions. The Attendance Sessions page offers closure
for sessions recovered from the server. The records page also offers closure
for a selected active session. The backend checks ownership and records the
closure in the audit log.

Recovered sessions have no local advertising or signing state. Close the
session and start a new one to establish fresh BLE and GATT state. The client
does not register a replacement key for an abandoned session. Expired sessions
are excluded from active discovery and do not block starting a new session.

## Offline dashboard investigation

The faculty dashboard retained its last successful response in widget state,
but a failed forced refresh replaced the API client's cached future. Navigating
away and returning could then lose the last successful response. The client now
restores the previous cached future on failure. Cache lifetime is limited to
the authenticated API client and credentials are cleared on logout.

Physical verification remains necessary. Load the faculty dashboard, disable
network connectivity, refresh, navigate away and return, then reconnect and
refresh. Check that the previous data remains visible with the offline indicator
after a failed refresh and that fresh data appears after reconnection.
