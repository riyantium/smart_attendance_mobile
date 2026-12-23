# Project handover

The Flutter app lives in `lib`, Android integration in `android`, and FastAPI in `backend/app`. Alembic revisions live in `backend/alembic/versions`. GitHub Actions runs tests, security scans and builds. `render.yaml` describes the free Render service. See [engineering and recovery](PHASE_9_10_FINAL_ENGINEERING.md) and [academic management](PHASE_7_8_ACADEMIC_MANAGEMENT.md) for the data model and operational procedures.

For local development create a Python 3.13 virtual environment in `backend`, install `requirements.txt`, copy `.env.example` to `.env` and configure a development database. Run `python -m alembic upgrade head` from `backend`, then `python -m uvicorn app.main:app --reload`. From the repository root run `flutter pub get`, `flutter analyze` and `flutter test`. Use a private HTTPS tunnel or explicitly configured development build for phones without USB. Never seed production.

Use `ble-v2` for this milestone. Keep Render auto-deploy disabled and review migrations before manual deployment. Use disposable PostgreSQL for integration tests. Follow [the demo guide](FINAL_DEMO_GUIDE.md) and [acceptance checklist](FINAL_TESTING_CHECKLIST.md) for device testing. Release signing secrets belong in GitHub Actions secrets. Preserve the keystore securely.
