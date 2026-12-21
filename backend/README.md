# Independent Smart Attendance backend

This is the self-contained FastAPI backend for the Flutter app. It does not
import or depend on `D:\projects\qr_attendance`.

## Windows PowerShell

From the repository root:

```powershell
py -3.13 -m venv backend\.venv
backend\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
python -m pip install -r backend\requirements.txt
Copy-Item backend\.env.example backend\.env
python -m alembic -c backend\alembic.ini upgrade head
python -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

For a quick development start, `AUTO_CREATE_DB=true` creates SQLite tables
automatically. Alembic remains the migration path for shared environments.

`backend/.env` is loaded relative to this backend directory even when commands
are launched from the repository root. Do not delete or reset an existing
database to recover a failed migration.

Demo users are created only when `ALLOW_DEMO_LOGIN=true` and are intended for
controlled development testing. Demo login is disabled by default and rejected
in production. Real accounts must be created or assigned passwords through the
administrator CLI or an authenticated admin account.

Copy `.env.example` to `.env`. Use a PostgreSQL URL later through
`DATABASE_URL`, for example from Supabase. Keep `SECRET_KEY` only on the
backend. BLE verification is explicit: `prototype` is discovery-only
development mode; `secure_gatt` enables the Ed25519 challenge-response path.
Neither BLE mode changes authentication requirements.

## Real authentication

`POST /auth/login` accepts a username or email and password. Passwords are
Argon2id hashes. Access tokens are short-lived; refresh tokens are opaque,
stored only as hashes, rotated on use, and revoked on logout or reuse.

The first administrator must be created interactively after migrations:

```powershell
python -m backend.app.admin_cli create-admin --username admin --name "System Administrator" --email admin@example.test
python -m backend.app.admin_cli set-password --identifier faculty-1
python -m backend.app.admin_cli set-password --identifier student-1
```

The commands prompt for passwords and never accept them as command-line
arguments. Existing user IDs and attendance relationships remain unchanged.
Administrators manage accounts through `/admin/users`; public registration is
not exposed.

