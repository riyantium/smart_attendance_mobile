# Phase 4.3 Android security audit and release hardening

Audit scope: `ble-v2` at the final Phase 4.3 audit commit, including Dart/Flutter source,
Android manifests and Gradle files, Python backend, dependency lockfiles,
native entry points, and GitHub Actions. No APK or private application binary
was uploaded to a public malware-scanning service.

## Findings

| Severity | Finding and evidence | Remediation/status |
| --- | --- | --- |
| High | The release build used `signingConfigs.debug` in `android/app/build.gradle.kts`. A debug-signed APK is not a distributable release artifact and has no trusted publisher identity. | Fixed. Release now requires an explicitly configured keystore and never falls back to the debug key. |
| High | Main `AndroidManifest.xml` had `android:usesCleartextTraffic="true"`, applying to release builds. | Fixed. Main/release is HTTPS-only; cleartext is enabled only in debug/profile manifests for local testing. |
| Medium | The app defaulted to `http://10.0.2.2:8000`, an emulator-only development URL. | Fixed. Release defaults to an empty URL and requires `--dart-define=BACKEND_URL=https://...`; debug retains the emulator default. |
| Medium | Android backup behavior was not explicitly disabled despite device-local GATT private keys. | Fixed. Backup/data-transfer exclusion rules and `allowBackup=false` were added. |
| Medium | CI produced a debug APK without a checksum, signature verification, SBOM, dependency scan, or secret scan. | Fixed. CI now verifies APK signatures, writes SHA-256 checksums, generates an SPDX SBOM, and adds OSV/Gitleaks/Bandit/pip-audit checks. |
| Low | GitHub Actions used mutable version tags. | Fixed in the touched workflows by pinning action references to reviewed commit hashes. |
| Informational | `flutter_blue_plus` is a proprietary-license package for commercial use according to its pub.dev license notice; it is free for education/nonprofit use under its stated terms. | Legal review is required before commercial distribution; this is not a malware finding. |

## Code and supply-chain review

The source review found no committed keystore, APK, native executable, private
key, cloud credential, API key, dynamic code loader, shell invocation from app
code, WebView, or unexpected outbound host. The only application network target
is the user-configured API URL; the release build requires an HTTPS value.

The current lockfiles pin the Flutter package graph (`pubspec.lock`) and Python
requirements, including the audited transitive runtime packages, are version-pinned. Known-vulnerability status must still be
treated as time-dependent; CI runs OSV against the lockfiles and `pip-audit`
against the Python requirements on every branch push/PR.

## Android permission justification

- `INTERNET`: backend login/session/attendance API; release uses HTTPS.
- `CAMERA`: scanning attendance QR codes.
- `BLUETOOTH_SCAN`: discovering the faculty BLE service.
- `BLUETOOTH_CONNECT`: connecting and discovering secure GATT characteristics.
- `BLUETOOTH_ADVERTISE`: faculty phone advertises the session service.
- `BLUETOOTH`/`BLUETOOTH_ADMIN` and fine location: compatibility for Android
  11 and earlier, limited with `maxSdkVersion=30`.
- BLE hardware is optional so unsupported devices can still display diagnostics.

The only exported Android component is the launcher `MainActivity`; it requires
exported status for the launcher intent. No additional exported service,
receiver, provider, or deep-link entry point exists.

## Release signing procedure

Generate a dedicated keystore outside the repository. Keep both the keystore
and passwords in a password manager/secret manager:

```powershell
New-Item -ItemType Directory -Force .\release-secrets | Out-Null
keytool -genkeypair -v `
  -keystore .\release-secrets\smart-attendance-release.jks `
  -alias smart-attendance-release `
  -keyalg RSA -keysize 4096 -validity 10000
```

Enter both passwords interactively when prompted; do not put them in shell
history. To copy only the Base64 keystore value to the clipboard:

```powershell
$bytes = [IO.File]::ReadAllBytes('.\release-secrets\smart-attendance-release.jks')
[Convert]::ToBase64String($bytes) | Set-Clipboard
```

Do not commit the `.jks` file. Add these
GitHub Actions secrets manually:

- `ANDROID_KEYSTORE_BASE64`: Base64 of the JKS file
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

The repository contains no credentials, so a signed release cannot be produced
until those secrets are configured. Use **Signed Android release** via
`workflow_dispatch`, enter an HTTPS backend URL, and inspect the generated
`apksigner --print-certs` output and checksum before distribution.

## CI evidence for this audit

Validated commit: `047b394234f19deee4dc95c533f52dc0ba2049d3`.

- Security audit run: [run 50743210042](https://github.com/riyantium/smart_attendance_mobile/actions/runs/50743210042) — OSV, Gitleaks, pip-audit and Bandit passed.
- APK run: [run 50743209809](https://github.com/riyantium/smart_attendance_mobile/actions/runs/50743209809) — backend tests, Alembic migration tests, Flutter analysis/tests, APK build, signature/integrity verification and SBOM generation passed.
- Debug APK SHA-256: `1d2dcfecb406654607c5a42429bbb883b6e9363a5140cb775d860d38f26f717e`.
- The debug APK verified with Android APK Signature Scheme v2 and one signer. It is still debug-signed and is not a production release artifact.
- APK/checksum artifact: [smart-attendance-ble-v2 artifact](https://github.com/riyantium/smart_attendance_mobile/actions/runs/50743209809/artifacts/17412888226).
- SPDX SBOM artifact: generated by the same run as `smart-attendance-sbom-047b394234f19deee4dc95c533f52dc0ba2049d3`.

## Chrome warning assessment

The previous artifact was a debug-signed APK downloaded from a GitHub Actions
artifact. Chrome can warn on directly downloaded/sideloaded APKs and on
unknown/debug signing identities. That is a plausible explanation, not a
clearance. It does not rule out malicious code. The new controls provide
publisher-signature, checksum, SBOM, dependency, secret, and static checks, but
they do not guarantee that Chrome or mobile antivirus will accept the APK.

## Residual limitations

Automated scanners cannot prove absence of malware, supply-chain compromise,
relay attacks, rooted-device extraction, or backend misconfiguration. The
release key remains a manual trust decision. A real release should also use
HTTPS certificate management, production authentication, a controlled package
identity, independent review of the final signed APK, and an internal malware
analysis process before public distribution.

