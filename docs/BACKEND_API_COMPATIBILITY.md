# Backend API compatibility

The independent backend under `backend/` preserves the routes used by
`lib/api_client.dart`:

| Mobile call | Backend route | Status |
| --- | --- | --- |
| `login` | `POST /auth/login` | Implemented; username/email plus Argon2id password |
| session restore | `GET /auth/me` | Implemented; access token validation |
| token refresh | `POST /auth/refresh` | Implemented; rotating, revocable refresh tokens |
| logout | `POST /auth/logout` | Implemented; access and refresh token revocation |
| `startSession` | `POST /sessions/start` | Implemented; faculty/admin only |
| `getQr` | `GET /sessions/{session_id}/qr` | Implemented; signed, short-lived token |
| `verifyAttendance` | `POST /attendance/verify` | Implemented in explicit prototype BLE mode |
| `health` | `GET /health` | Implemented |
| `requestFallback` | `POST /faculty-codes` | Implemented |
| `submitFallback` | `POST /faculty-codes/{code_id}/verify` | Implemented |
| `confirmFallback` | `POST /faculty-codes/{code_id}/confirm` | Implemented |
| `attendance` | `GET /attendance/{session_id}` | Implemented; returns a JSON list |

Admin account management is available only to authenticated administrators:
`GET /admin/users`, `POST /admin/users`, and `PATCH /admin/users/{user_id}`.
Student history is available at `GET /attendance/my`. Demo login remains at
`POST /auth/demo-login` solely for explicit development configuration and is
disabled by default and in production.

The mobile client's `_request` currently normalizes every response as a JSON
object, while attendance retrieval returns a JSON list. That method is not
currently used by the UI and should be adjusted before adding history screens.

The close-session route is available to future UI work:
`POST /sessions/{session_id}/close`.

## Verification boundary

`POST /attendance/verify` preserves the existing prototype and secure GATT
behavior. Prototype mode validates QR signature, expiry, session, nonce and BLE
identifier, but does not claim that the client-generated challenge proves
physical presence. Secure GATT continues to require the server-issued
Ed25519 challenge-response proof and replay protection.

