# Contributing to NotchFlow

Thanks for considering contributing to **NotchFlow**!

## Development Setup

1. Install Xcode Command Line Tools (`xcode-select --install`) and CMake (`brew install cmake`).
2. Clone the repo and build locally:
   ```bash
   git clone https://github.com/DigitalOtakuX/NotchFlow.git
   cd NotchFlow
   ./scripts/build-local.sh
   ```
3. Run the regression tests before opening a pull request:
   ```bash
   ./scripts/test.sh
   ```

## Guidelines

- **Keep it local and lightweight:** Avoid external runtime dependencies, telemetry, or background polling when event-driven APIs (`DispatchSource`, `AXObserver`, `CoreAudio` listeners, `IOBluetooth` callbacks) can do the job at `0%` idle CPU.
- **Stay faithful to macOS aesthetics:** Match Apple's native Liquid Glass, SF Symbols, spring motion, and compact proportions without cluttering the notch.
- **Main-thread safety:** Always dispatch AppKit / `@Observable` / SwiftUI mutations to `@MainActor` (especially from `IOBluetooth`, `CoreAudio`, `NWListener`, or `AXObserver` callbacks).
- **Keep scope focused:** NotchFlow is intentionally a clean, focused notch utility hub.
