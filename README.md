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

## Build without using local Android/Gradle space

The repository includes a GitHub Actions workflow at `.github/workflows/build-apk.yml`. After this project is pushed to a GitHub repository:

1. Open the repository on GitHub.
2. Select **Actions**.
3. Select **Build Android APK**.
4. Select **Run workflow**.
5. Download the `smart-attendance-debug-apk` artifact.

Your phone can be disconnected while GitHub builds the APK. The resulting APK can be installed on two physical Android phones for BLE testing.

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
