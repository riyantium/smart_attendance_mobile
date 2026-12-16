# Backend API compatibility

The independent backend under `backend/` preserves the routes used by
`lib/api_client.dart`:

| Mobile call | Backend route | Status |
| --- | --- | --- |
| `login` | `POST /auth/demo-login` | Implemented; development-only demo accounts |
| `startSession` | `POST /sessions/start` | Implemented; faculty/admin only |
| `getQr` | `GET /sessions/{session_id}/qr` | Implemented; signed, short-lived token |
| `verifyAttendance` | `POST /attendance/verify` | Implemented in explicit prototype BLE mode |
| `health` | `GET /health` | Implemented |
| `requestFallback` | `POST /faculty-codes` | Implemented |
| `submitFallback` | `POST /faculty-codes/{code_id}/verify` | Implemented |
| `confirmFallback` | `POST /faculty-codes/{code_id}/confirm` | Implemented |
| `attendance` | `GET /attendance/{session_id}` | Implemented; returns a JSON list |

The mobile client's `_request` currently normalizes every response as a JSON
object, while attendance retrieval returns a JSON list. That method is not
currently used by the UI and should be adjusted before adding history screens.

The close-session route is available to future UI work:
`POST /sessions/{session_id}/close`.

## Verification boundary

`POST /attendance/verify` accepts the existing `ble_challenge` field only when
`BLE_VERIFICATION_MODE=prototype`. The backend validates QR signature, expiry,
session, nonce and BLE identifier, but does not claim that the client-generated
challenge proves physical presence. In `secure_gatt` mode it returns `503` until
a server-issued GATT challenge-response protocol exists.
