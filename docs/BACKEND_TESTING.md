# End-to-end backend and phone testing

From `D:\projects\smart_attendance_mobile` in PowerShell:

```powershell
py -3.14 -m venv backend\.venv
backend\.venv\Scripts\Activate.ps1
python -m pip install -r backend\requirements.txt
Copy-Item backend\.env.example backend\.env
python -m alembic -c backend\alembic.ini upgrade head
python -m uvicorn app.main:app --app-dir backend --host 0.0.0.0 --port 8000
```

Find the computer's LAN address:

```powershell
Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object {$_.InterfaceAlias -notmatch 'Loopback' -and $_.IPAddress -notlike '169.254*'} |
  Select-Object InterfaceAlias,IPAddress
```

On each phone, enter `http://<LAN-IP>:8000` in Backend URL. Do not use
`10.0.2.2` on physical phones; that address is for the Android emulator.

Install the GitHub Actions APK on both phones without USB debugging. On phone
A choose Faculty and start a session. On phone B choose Student 1, scan the QR,
scan BLE, and submit verification. Confirm `PRESENT`, then repeat and confirm a
duplicate rejection. Exercise the faculty-approved fallback with BLE stopped,
then close the session and confirm QR retrieval is rejected.

Standalone diagnostics remains backend-independent and never creates attendance.
