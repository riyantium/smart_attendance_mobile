# Two-phone testing

1. Start the FastAPI backend on the same Wi-Fi network as both phones and use
   its HTTPS URL, or the host LAN URL for local-only testing. Do not use
   `10.0.2.2` on physical phones.
2. Install the same debug APK on both phones. A debug APK update requires
   uninstalling an APK signed with a different key, or using the same CI
   signing key; uninstalling clears local app data.
3. On phone A, log in as Faculty, start a session, and confirm the UI says
   advertising is active.
4. On phone B, log in as Student, scan the displayed QR, then scan BLE. Verify
   only after the matching faculty signal is shown.
5. Confirm the backend response is `PRESENT`, then repeat it to confirm the
   duplicate is rejected.
6. Use BLE diagnostics on both phones. In standalone mode, advertise the test
   identifier on A and scan on B; this mode never calls attendance APIs.

Repeat with Bluetooth disabled/enabled, denied and permanently denied
permissions, Android 11 and Android 12+, different manufacturers, 1 m/5 m and
adjacent-room distances, multiple students, and the backend stopped. Record
manufacturer, Android version, result, RSSI range and diagnostic logs. Physical
BLE success has not been claimed by automated tests.
