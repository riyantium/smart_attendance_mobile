# Academic management and reporting

## Architecture

The additive revision `0004_academic` creates academic tables. Existing users, sessions, attendance and audit records remain unchanged. Legacy sessions have no lecture link and never enter academic percentages. No data is automatically seeded.

Departments contain programs. Academic years and programs identify semesters, which contain divisions and optional practical batches. Subjects are definitions within a program. An offering connects a subject to a division and optionally a batch. Faculty profiles have dated offering assignments. Student profiles have institutional identifiers, dated class memberships and dated subject enrollments. Timetables describe weekly or one-time schedules. A lecture is a dated occurrence with a state and an optional attendance session.

At lecture start, eligible students are snapshotted from active class membership and subject enrollment on the lecture's local date. Later enrollment changes do not rewrite that snapshot. A lecture can have one session. Cancelling a planned lecture creates no attendance opportunity. Closing or finalizing a conducted session makes its snapshot eligible for reporting. Corrections append an actor, decision, reason and timestamp; original verification evidence remains intact.

The configured timezone is `INSTITUTION_TIMEZONE` (default Asia/Kolkata). Actual timestamps are UTC. `ATTENDANCE_THRESHOLD` defaults to 75 and is a configurable planning value.

## Workflows

Administrators open Academics → Manage, create departments, years, programs, semesters, divisions, batches, subjects and profiles, then create class memberships, assignments, offerings and enrollments in dependency order. Create accounts under User Management first. Use IDs shown in the lists to link entities. Archive historical entities with the Active switch. Configure timetables using weekday 0 for Monday through 6 for Sunday, or a one-time date.

Faculty open Academics → Timetable to start an assigned occurrence. Prepare an additional lecture under Plan lecture with a reason. The existing session screen handles QR, GATT, fallback and closure. Students see their timetable and use Mark Attendance as before. Reports and analytics are scoped to the current role.

## API

All academic endpoints require bearer authentication.

- `GET /academics/manage-schema`, `GET/POST /academics/manage/{kind}`, `PATCH /academics/manage/{kind}/{id}` are administrator-only.
- `GET /academics/profile`, `GET /academics/offerings`, `GET /academics/timetable` provide role-scoped views.
- `POST /academics/lectures` plans an occurrence. `POST /academics/timetables/{id}/prepare` materializes a scheduled occurrence.
- `POST /academics/lectures/{id}/start`, `/cancel`, `/reschedule`, `/finalize`, `/corrections` enforce assignment and role checks.
- `GET /academics/analytics`, `GET /academics/reports/{type}`, `GET /academics/exports/{type}?format=xlsx|csv` accept year_id, semester_id, department_id, division_id, batch_id, offering_id, student_id, lecture_id, student_search, from_date and to_date filters.
- Report types are student, subject, lecture, division, batch, shortage, monthly and semester. Reports are bounded to 5,000 rows per download. Android uses the system document picker and can share the saved document.

## Calculations

Each finalized lecture contributes one opportunity per snapshotted eligible student. Present means a verified record or the latest authorized PRESENT correction. An ABSENT correction overrides the recorded result. Absent equals eligible opportunities minus present. Overall percentage is 100 × total present / total opportunities. With no opportunities the percentage is N/A. The planning calculation assumes every future opportunity is eligible and all future lectures are attended when calculating recovery. Miss allowance assumes all intervening future lectures are missed. An unreachable 100% target has no finite recovery count.

## Migration and deployment

Run tests against SQLite and a disposable PostgreSQL database before deployment. Take an encrypted PostgreSQL public-schema backup and verify restoration in an isolated database. Confirm the production revision is 0003 and record current counts. Render auto-deploy must remain disabled until the reviewed commit and backup are ready. Deploy the reviewed commit manually. Render runs Alembic upgrade before starting the new API. Verify revision 0004, row counts, foreign keys and sequences. The old APK continues to use legacy endpoints.

Do not downgrade 0004 in place. If deployment fails, preserve the database, inspect the migration transaction and logs, and redeploy compatible code with an appropriate migration runner. Restore only into a separate database for investigation. Reconcile any new academic writes before any approved recovery.

Render auto-deploy was confirmed disabled before the schema-changing push. Use Render's Manual Deploy → Deploy a specific commit and select the reviewed `ble-v2` commit. Keep auto-deploy disabled and retain the existing environment settings. The start command runs Alembic before serving traffic. Check the deployment log for revision 0004 and a healthy HTTPS service before building the cloud APK.

An encrypted public-schema backup and isolated restore were verified before deployment. The encrypted file is under the ignored `backend/backups/` directory. Keep its passphrase separately in a password manager. The snapshot contained 5 users, 38 sessions, 15 attendance records, 202 audit entries and 9 fallback codes. Its attendance methods were 6 secure GATT, 5 BLE prototype and 4 faculty approved. A disposable clone was upgraded from 0003 to 0004 and compared with the snapshot. Production counts can grow during normal use. Never restore over the live database. For recovery, decrypt the backup into a restricted temporary location and use `pg_restore` into a separate PostgreSQL database, then compare counts and constraints before deciding on any recovery. Preserve the live database and consult the database administrator before switching connections.

## Local demo

From the repository root, using a development SQLite database:

```powershell
.\backend\.venv\Scripts\python.exe -m alembic -c backend\alembic.ini upgrade head
.\backend\.venv\Scripts\python.exe -m backend.app.seed_academics --confirm-local-demo --faculty-user faculty-1 --student-user student-1
```

The seed uses deterministic IDs, creates no passwords or attendance and refuses production or PostgreSQL. Omit account arguments to create only the synthetic structure.

## Validation and limitations

Use `python -m pytest -q` from backend, with TEST_POSTGRES_URL pointing to a disposable attendance_test database for PostgreSQL tests. Run `flutter analyze` and `flutter test` from the root. Run the isolated benchmark with `python -m tests.benchmark_academics` from backend. Synthetic timings depend on the host and do not establish classroom capacity.

Local SQLite benchmark with 500 synthetic students, 30 faculty and 50,000 records measured 106.5 ms for the overall count, 41.1 ms for a department filter and 44.2 ms for a filtered 500-row report. These measurements exclude seeding and network latency.

Local validation passed 42 backend tests using SQLite and PostgreSQL 17, including an upgrade of an isolated restored production snapshot. The rehearsal preserved counts and checked three sequences and foreign-key validity. Flutter analysis and all 24 Flutter tests passed. Bandit reported no findings and pip-audit reported no known vulnerabilities in the pinned Python requirements. These checks do not establish production security or physical-device acceptance.

The manually deployed backend at `83870ada06ba3b1d5ae3ec78096a876bb07e2cce` reported healthy HTTPS and secure GATT mode. A read-only production check confirmed revision 0004, the snapshot counts and zero duplicate attendance pairs or unvalidated foreign keys. Admin, faculty and student login, refresh and logout succeeded. The existing faculty and student accounts still need academic profiles and assignments before their academic views can be populated. The follow-up commit changes Flutter presentation and documentation only, so no additional backend migration or deployment is needed.

Academic access is enforced on the API. Students see their own opportunities, faculty see their assigned lecture records, and administrators manage academic entities. Report downloads require authentication and are capped at 5,000 rows. The lecture matrix is capped at 50,000 cells. Weekly and monthly trends display the most recent 104 weeks and 120 months. Legacy attendance remains available through existing history screens.

Physical acceptance remains pending. Test admin setup and scoped timetable access with one phone. With two phones, test secure GATT, duplicate prevention, fallback approval/rejection, stale QR without logout, session recovery and closure. Verify finalized totals and export after reconnecting. Check legacy history remains accessible.
