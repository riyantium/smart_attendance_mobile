# Phase 9 and 10 engineering handover

## Architecture and features

Flutter provides role navigation, secure token storage, academic forms, QR scanning, BLE advertising and GATT exchange. FastAPI authenticates users and authorizes all writes. SQLAlchemy and Alembic manage PostgreSQL in Supabase and SQLite for local development. Render serves HTTPS. Academic tables represent departments, years, programs, semesters, divisions, batches, subjects, offerings, profiles, assignments, enrollments, timetables, lectures, eligibility snapshots and corrections. Existing attendance remains in the attendance tables.

An administrator creates accounts and academic relationships. Faculty start an assigned lecture, register a session key and display a signed, expiring QR. Students scan it and exchange a server-issued challenge over GATT. The backend checks the signature, session, student, QR binding, expiry and one-time challenge consumption. The attendance unique constraint prevents duplicate records. Faculty can approve a fallback request and close the session. Finalized eligibility snapshots drive present and absent totals. Corrections append an audit entry. Reports require authentication and neutralize spreadsheet formulas.

## Security review

Argon2id hashes passwords. Short-lived access tokens, rotated refresh tokens, revocation and role checks protect API operations. Production requires HTTPS, PostgreSQL with TLS, secure GATT, a strong secret and an enabled credential gate. Android disables backup and cleartext in release. The app uses secure storage for tokens. BLE names and signal strength cannot prove a classroom boundary. A sophisticated relay remains possible. Independent penetration testing and physical classroom capacity validation remain outstanding.

The API now returns security headers and a request ID. Structured request logs include route templates, status and duration without credentials or request bodies. Production errors return a generic message. The Blueprint now restricts forwarded headers to `FORWARDED_ALLOW_IPS`, defaulting to loopback, and disables raw access logs. Before any approved deployment, verify the actual Render proxy addresses and HTTPS behavior. Trusting all forwarded headers can permit spoofing where the service is directly reachable. Existing deployed settings remain unchanged until a manual deployment.

## Operations and recovery

Keep Render auto-deploy disabled. Set `APP_ENV=production`, `AUTO_CREATE_DB=false`, `ALLOW_DEMO_LOGIN=false`, `BLE_VERIFICATION_MODE=secure_gatt`, `CREDENTIALS_ROTATED=true`, a strong `SECRET_KEY` and a TLS `DATABASE_URL` in the secret manager. Set `CORS_ORIGINS` only to approved HTTPS origins. Never print environment values. Restrict `FORWARDED_ALLOW_IPS` to the trusted proxy network and validate HTTPS forwarding in staging.

Before a manual deployment, inspect the current Alembic revision and counts using read-only access. Make an encrypted PostgreSQL custom-format backup with `pg_dump` using a private prompt or protected environment. Store the passphrase separately. Restore into a disposable database using `pg_restore --no-owner --no-acl`, compare row counts, attendance methods, foreign keys, unique constraints and sequences, then rehearse `alembic upgrade head` there. Never restore over production. Backups contain credential hashes and require restricted storage.

Render runs Alembic before starting the API. Check `/health` for database connectivity and the credential gate, then verify authenticated role access. Monitor request status and duration, database pool usage and database connection limits. The PostgreSQL pool is capped at five connections per process. During an outage check Render and Supabase status, deployment logs and connection exhaustion. Preserve the database and logs. Roll back application code only after checking schema compatibility. Restore a backup into a separate database for investigation and reconcile writes before an approved recovery.

## Testing and performance

From `backend`, run `python -m pytest -q`. Set `TEST_POSTGRES_URL` to a disposable database named `attendance_test` for PostgreSQL integration and migration tests. Run `python -m tests.load_classroom --sizes 30 60 100 --workers 4` for isolated synthetic API load. It uses temporary SQLite databases, real password verification, refresh, two faculty sessions, signed challenges, duplicate attempts, fallback, dashboard and report requests. It reports latency percentiles, throughput, CPU time and record consistency. This measures in-process API concurrency, including SQLite write contention, and does not establish physical BLE capacity or Render performance. Run `flutter analyze` and `flutter test` from the root.

## Release engineering

The development workflow builds one debug APK with the verified HTTPS backend URL, checks its signature and ZIP integrity, produces SHA-256 and an SBOM. Debug signatures are for testing. For distribution, choose an institution-owned application ID and version in `pubspec.yaml`, generate a dedicated keystore with `keytool -genkeypair -v -keystore attendance-release.jks -keyalg RSA -keysize 4096 -validity 10000 -alias attendance`, and store it in a protected location. Supply `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD` as GitHub Actions secrets. Dispatch Signed Android release with the HTTPS origin. The workflow builds APK and AAB, verifies signatures and checksums, and removes the temporary keystore. Preserve the signing key for future updates. No signing credentials are included in the repository.

## Readiness limits

## Measured classroom simulation

The local Windows SQLite run used four workers and two academic faculty sessions. All expected requests completed with zero unexpected errors and zero duplicate attendance records. The workload included real password verification and token rotation. Latencies include in-process client overhead and database contention.

| Students | Requests | Seconds | Requests/s | p50 ms | p95 ms | p99 ms | CPU seconds |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 30 | 202 | 14.11 | 14.32 | 59.61 | 1263.76 | 2158.77 | 19.11 |
| 60 | 388 | 37.59 | 10.32 | 163.45 | 1560.04 | 2457.92 | 41.58 |
| 100 | 636 | 71.59 | 8.88 | 140.06 | 2213.48 | 3522.74 | 66.69 |

Argon2 verification and SQLite writes are likely contributors to latency. These measurements do not establish production throughput. Peak memory and checked-out connections were not measured in this run. Measure them on a representative isolated PostgreSQL environment before sizing a deployment.

## Continuation

If interrupted, inspect `git status` and the latest `ble-v2` commit. Preserve existing changes. Run backend tests with a disposable PostgreSQL database, Flutter analysis and tests, then the security workflow. Push normally to `ble-v2` and dispatch one development APK with the documented HTTPS origin. Verify workflow steps and artifact availability. Keep Render auto-deploy disabled. Continue Phase 9 and 10 documentation and report any remaining blockers without claiming physical acceptance.

Physical two-phone acceptance and classroom-scale radio tests remain pending. Verify background and resume behavior, Bluetooth permission changes, multiple nearby faculty sessions and connection failures on real devices. Backend challenge expiry and relay resistance depend on server checks and the physical environment. Automated scans cannot certify security. Release signing, a final application identity and independent security review remain prerequisites for distribution.
