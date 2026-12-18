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

The default development users are `faculty-1`, `student-1`, `student-2`, and
`student-3`. This login mode is not production authentication.

Copy `.env.example` to `.env`. Use a PostgreSQL URL later through
`DATABASE_URL`, for example from Supabase. Keep `SECRET_KEY` only on the
backend. BLE verification is explicit: `prototype` is discovery-only
development mode; `secure_gatt` enables the Ed25519 challenge-response path.
Neither mode makes demo login production authentication.
