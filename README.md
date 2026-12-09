# Smart Attendance Mobile

Flutter prototype for the QR + BLE attendance workflow.

## What is included

- Faculty demo login and session creation.
- Temporary BLE service advertising on supported devices.
- Signed QR display from the FastAPI backend.
- Student camera QR scanning.
- Student BLE service scanning.
- Backend attendance verification.

## Run on Android

Start the backend from `D:\projects\qr_attendance`:

```powershell
uvicorn app:app --host 0.0.0.0 --port 8000
```

Then, in this project:

```powershell
flutter pub get
flutter devices
flutter run
```

For an Android emulator, use `http://10.0.2.2:8000` as the backend URL. For a physical phone, use the computer's LAN IP, for example `http://192.168.1.20:8000`, and keep both phones on the same network.

Use two physical Android phones for BLE testing. The emulator cannot test the Bluetooth radio. Grant camera and Bluetooth permissions when prompted.

## Prototype security boundary

The app scans for the temporary service UUID issued by the backend. BLE discovery is real, but the current challenge value is still a prototype placeholder; production should add a signed GATT challenge-response before treating BLE as strong attendance evidence.

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
