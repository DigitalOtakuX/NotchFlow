<p align="center">
  <img src="assets/AppIcon.png" width="108" height="108" alt="NotchFlow App Icon" />
</p>

<h1 align="center">NotchFlow</h1>

<p align="center">
  <strong>A native macOS Liquid Glass notch hub for Now Playing, Notifications, Downloads, Focus, Alarms, AI Dock, Drop, Undo, Desktops, and Connected Devices.</strong>
</p>

<p align="center">
  <a href="https://github.com/DigitalOtakuX/NotchFlow/releases/latest"><img src="https://img.shields.io/github/v/release/DigitalOtakuX/NotchFlow?style=flat-square&label=Download&color=0A84FF" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-Native%20AppKit%20%2B%20SwiftUI-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
  <img src="https://img.shields.io/badge/Privacy-100%25%20Local-34C759?style=flat-square" alt="100% Local" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
</p>

<p align="center">
  <a href="https://github.com/DigitalOtakuX/NotchFlow/releases/latest"><strong>⬇️ Download NotchFlow.dmg (macOS 14.0+)</strong></a>
</p>

---

## Why NotchFlow?

NotchFlow turns your Mac's notch into a quiet, adaptive **Apple Liquid Glass** hub that stays out of your way until you need it — no bloat, no cloud accounts, and zero telemetry.

- **Pure DynamicBar-style silhouette:** Pitch-black top notch melting seamlessly into frosted macOS Liquid Glass, opening cleanly to **Now Playing** on hover and expanding smoothly only when a card needs more room.
- **Context-aware automatic opening:** Moving your pointer to the notch automatically opens straight to whatever is visible or just happened (music playing, a finished download, a new screenshot, a notification, a completed AI task, a file conversion, or a connected device) — no hunting across tabs.
- **Area-aware trackpad scrolling:** Two-finger horizontal scroll browses files/tiles when your cursor is over a horizontal strip, and glides between notch pages when your cursor is along the bottom bar or on other tabs.
- **Full-screen aware:** Stays hidden over full-screen videos and apps, yet reveals smoothly when a notification arrives, a device connects, or a download finishes.

---

## Core Features

| Surface | Highlights |
| --- | --- |
| **Now Playing** | Standalone Liquid Glass player with `matchedGeometryEffect` artwork morphing, real-time CoreAudio `vDSP` FFT bass visualizer (`0%` CPU when paused), hover-expanding volume slider, audio output picker, and automatic browser-audio filtering. |
| **Notifications** | Intercepts macOS Notification Center banners via Accessibility (`AXObserver`), auto-dismisses right-side toasts, and displays a **5-second Liquid Glass notch banner** (even over full-screen apps) with a **`×` Close** button and pause-on-hover. Closing before 5s dismisses cleanly; timing out stores it in the **Notifications** tab with individual clear and **Clear All**. |
| **Downloads & Shelf** | Event-driven watchers (`0%` idle CPU) for `~/Downloads` (tracks active in-progress downloads + stages finished files) and macOS screenshots. Quick Look on click, open on double-click, drag out anywhere, one-click Copy, AirDrop, or Convert. |
| **Focus Session** | Clean 15 / 25 / 50-minute or custom countdown timer beside the notch with optional keep-Mac-awake (`IOPMAssertion`). |
| **Today & Alarms** | Next Calendar event with one-click Join, custom Alarms with snooze/stop, and iPhone Live Activities. |
| **AI Dock** | Live remaining quotas (**Antigravity / Gemini** via official `agy usage --json`, **Claude & ChatGPT** via persistent Usage Sync window, and local **Ollama** `/api/ps`) plus live running tasks and green `✓` completion peeks via non-blocking Antigravity (`~/.gemini/config/hooks.json`) and Claude Code (`~/.claude/settings.json`) hooks, alongside a long-running terminal build watcher. |
| **Drop & Offline Convert** | Drag files onto the notch for **Shelf**, **Convert** (100% offline native ImageIO / PDFKit / AVFoundation / zip: Photos → PDF, HEIC/PNG → JPG/PNG, Compress Video, Extract Audio, PDF → PNG, Zip), or **Drop** (local LAN/Bluetooth peer sharing). |
| **Undo (Click to Restore)** | Recently quit apps and moved, renamed, or trashed Finder files — click any tile to restore, hover `×` to dismiss, or click **Clear**. |
| **Desktops** | Compact macOS Spaces switcher featuring your active desktop above a quick icon strip of your remaining desktops. |
| **Connected Devices** | Automatic left-side device icon + right-side battery `%` (IOBluetooth + IOKit HID) or Bluetooth / AirPlay / HDMI badge whenever mice, headphones, AirPods, speakers, keyboards, TVs, or external displays connect. |

---

## Install

### Download Prebuilt `.dmg` (Recommended)
1. Download **`NotchFlow-1.0.0.dmg`** from the [**Latest Release**](https://github.com/DigitalOtakuX/NotchFlow/releases/latest).
2. Open the `.dmg` and drag **NotchFlow.app** into **Applications**.
3. **First launch (unsigned open-source build):** Since this release is not notarized with a paid Apple Developer ID, macOS Gatekeeper may show an unverified app warning on first open. Clear the quarantine flag once in Terminal, then open normally:
   ```bash
   xattr -cr /Applications/NotchFlow.app
   open -a /Applications/NotchFlow.app
   ```

---

## Build from Source

### Prerequisites
- **macOS 14.0+** *(macOS 26+ recommended for native Liquid Glass)*
- **Xcode Command Line Tools:** `xcode-select --install`
- **CMake:** `brew install cmake`

### Build & Install Locally

```bash
git clone https://github.com/DigitalOtakuX/NotchFlow.git
cd NotchFlow

# Compile native binary, bundle MediaRemote adapter, sign, and install to /Applications
./scripts/build-local.sh --install
open -a /Applications/NotchFlow.app
```

### Build a Universal Release `.dmg`

```bash
./scripts/build.sh
```

> **Tip — Keeping macOS permissions across rebuilds:**
> Ad-hoc signed builds (`codesign -`) reset macOS Accessibility/Bluetooth grants on each rebuild. Create a free local signing certificate named **`NotchFlow Self-Signed`** in **Keychain Access → Certificate Assistant → Create a Certificate → Code Signing** (or export `NOTCHFLOW_SIGN_IDENTITY="Your Identity"`). Both build scripts detect and use it automatically.

### Run Unit Tests

```bash
./scripts/test.sh
```

---

## Keyboard Shortcuts & URL Actions

| Shortcut | Action |
| --- | --- |
| `⌃⌥Space` | Open or close NotchFlow |
| `⌃⌥V` | Clipboard history |
| `⌃⌥N` | Floating note |
| `⌃⌥Z` | Undo last closed app or moved file |
| `⌃⌥P` | Toggle privacy mode |

NotchFlow also supports local `notchflow://` automation URLs for scripts and Shortcuts:
- `notchflow://timer` — Start a Focus session
- `notchflow://notifications` — Open stored Notifications
- `notchflow://shelf` — Open Downloads & Shelf
- `notchflow://agent?id=deploy&name=Deploy&status=Building…` (and `&done=1` to finish with a green `✓` peek)
- `notchflow://notify?title=Export+Done&body=Ready+in+Downloads` *(when Shortcuts alerts are enabled in Settings)*

---

## Permissions & Privacy

NotchFlow runs **100% locally** on your Mac — no analytics, no accounts, and no background network calls unless you explicitly open Usage Sync or run local CLI checks.

| Permission | Why it's used |
| --- | --- |
| **Accessibility** | Read & auto-dismiss right-side macOS notification banners into the notch, and switch Desktops. |
| **Bluetooth** | Show instant connect cards and battery levels for mice, headphones, AirPods, speakers, and keyboards. |
| **System Audio Capture** | Drive the live FFT bass visualizer while music is playing (`0%` CPU when paused). |
| **Desktop / Downloads** | Watch for newly saved screenshots and completed downloads for Shelf. |
| **Calendar** *(optional)* | Show your upcoming meeting and one-click Join link in Today. |

---

## Project Layout

```text
NotchFlow/
├── src/                      # Native SwiftUI + AppKit sources
│   ├── Island.swift          # Panel controller, fullscreen reveal, area-aware scrolling
│   ├── IslandViews.swift     # Liquid Glass surface, compact wings, peeks, page dots
│   ├── Cards.swift           # Now Playing, Notifications, Shelf & Downloads, Focus, Today
│   ├── Live.swift            # 5s notification banner, AXObserver capture & stored tray
│   ├── ScreenshotWatcher.swift # Zero-CPU Downloads & Screenshot folder watchers
│   ├── AgentMonitor.swift    # AI Dock, loopback hook server (127.0.0.1:47392), build watcher
│   ├── ProviderUsage.swift   # Official `agy usage --json`, persistent Usage Sync, Ollama `/api/ps`
│   ├── Devices.swift         # Universal Bluetooth / HID / Audio / Display connect cards
│   ├── DropConverter.swift   # 100% offline native file converter
│   ├── AudioSpectrum.swift   # Real-time CoreAudio Process Tap + Accelerate vDSP FFT
│   └── ...
├── tests/                    # Standalone Swift regression test suites
├── scripts/                  # Local build, universal DMG build, and test runner
├── assets/                   # App icon master, Info.plist, entitlements
└── third_party/              # Vendored mediaremote-adapter (BSD-3) & SkyLight reference (MIT)
```

---

## License & Attribution

Released under the **MIT License** — see [LICENSE](LICENSE).

- Built upon the open-source foundation of [Veylit](https://github.com/code-savan/veylit) (MIT License).
- Media playback adapter powered by [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD-3-Clause).
- Fullscreen window helper inspired by [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow) (MIT License).
