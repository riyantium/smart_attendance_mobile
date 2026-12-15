# Troubleshooting

- **No signal:** enable Bluetooth, grant Nearby devices, keep both screens
  awake, and use the diagnostics page. Some phones cannot advertise as a BLE
  peripheral.
- **Location prompt on older Android:** grant location while using the app;
  Android 11 and below require it for BLE discovery.
- **Session mismatch:** scan the QR generated for the currently open faculty
  session; arbitrary Bluetooth devices are rejected.
- **Backend unreachable:** configure a reachable HTTPS/LAN URL. A failed
  backend call remains failed or pending; it is never reported as attendance.
- **APK will not update:** uninstall the earlier APK if its signing key differs,
  then install the new artifact.
