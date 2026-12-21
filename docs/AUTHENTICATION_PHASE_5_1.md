# Phase 5.1 authentication and user management

## Windows PowerShell setup

Run from `D:\projects\smart_attendance_mobile`:

```powershell
py -3.13 -m venv backend\.venv
backend\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
python -m pip install -r backend\requirements.txt
Copy-Item backend\.env.example backend\.env
notepad backend\.env
```

For local development, set a non-production `SECRET_KEY`. Keep
`ALLOW_DEMO_LOGIN=false` unless controlled demo login is explicitly required.
Never set it to true in production.

Apply the migration without deleting the existing database:

```powershell
python -m alembic -c backend\alembic.ini upgrade head
```

Create the first administrator. Each command prompts securely for a password;
passwords are not placed in PowerShell history:

```powershell
python -m backend.app.admin_cli create-admin --username admin --name "System Administrator" --email admin@example.test
python -m backend.app.admin_cli set-password --identifier faculty-1
python -m backend.app.admin_cli set-password --identifier student-1
```

Start the backend from the repository root:

```powershell
python -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

## Authentication API

- `POST /auth/login`: username/email and password; returns access and refresh tokens.
- `POST /auth/refresh`: rotates a refresh token and returns a new token pair.
- `POST /auth/logout`: revokes the supplied refresh token and current access token.
- `GET /auth/me`: restores the authenticated account.
- `GET /admin/users`, `POST /admin/users`, `PATCH /admin/users/{id}`: admin-only account management.

The mobile app stores tokens in encrypted Android secure storage, restores the
session on launch, refreshes once after an expired access token, and clears
credentials on logout or failed refresh. Student, faculty and admin controls
remain role-restricted; the existing secure GATT, QR and faculty fallback
flows are unchanged.

## Installing the APK without USB

Download the APK from the GitHub Actions artifact, transfer it to each Android
phone by an approved method, and install it. Configure the backend URL in the
app. For local Wi-Fi testing, use the Windows host's LAN address rather than
`10.0.2.2`, for example `http://192.168.1.20:8000` in a development build.
Release builds require an HTTPS backend URL.

The app's development demo buttons work only when both the app is a debug build
and the backend has `ALLOW_DEMO_LOGIN=true`. Use real administrator-created
accounts for normal testing.

