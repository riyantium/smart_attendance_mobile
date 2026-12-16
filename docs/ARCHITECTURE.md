# Architecture

`ApiClient` owns HTTP authentication and backend contracts. `BleService` owns
permission checks, adapter state, peripheral advertising, scanning lifecycle,
and diagnostic logging. `BleProtocol` contains pure matching/redaction helpers
so protocol behavior can be tested without Bluetooth hardware. UI screens only
orchestrate the workflow.

The independent FastAPI service in `backend/` owns authentication, session
creation, signed QR issuance, attendance decisions, fallback approval, audit
records, and persistence. SQLAlchemy models are migrated through Alembic and
support SQLite locally or PostgreSQL through `DATABASE_URL`.

Attendance requires the signed short-lived QR, the session BLE identifier, and
the backend decision. A BLE failure does not silently become QR-only. The
backend's faculty-code endpoints are the controlled fallback and record the
verification method; duplicate attendance is protected by the SQLite unique
constraint.

The next security increment is a backend-issued challenge bound to student and
session, delivered through a GATT read/write exchange, with a server-verified
response and one-time expiry. RSSI and discovery alone must never be used as
cryptographic proof. Relay attacks remain possible for phone-to-phone BLE.
The backend's `secure_gatt` mode currently rejects verification until that
protocol exists; only explicit development `prototype` mode accepts the
current discovery evidence.
