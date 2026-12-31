# Security & Privacy Policy

## Local-First Design
- **Zero telemetry:** NotchFlow never phones home, collects analytics, or uploads user files.
- **Loopback-only hooks:** The optional AI Dock hook listener binds strictly to `127.0.0.1:47392` (loopback only, unreachable from other machines on your network).
- **No credential scraping:** NotchFlow never reads browser cookie databases or private tokens from other apps. Usage Sync uses an isolated user-initiated macOS `WKWebView` only when you sign in explicitly.
- **Transparent macOS permissions:** Accessibility, Bluetooth, System Audio, and folder watchers are used strictly for their visible local features and can be revoked anytime in **System Settings → Privacy & Security**.

## Reporting a Vulnerability
If you find a security issue, please open a private security advisory on GitHub at:
https://github.com/DigitalOtakuX/NotchFlow/security/advisories/new
