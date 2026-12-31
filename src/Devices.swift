// Universal Device Connection Cards (Bluetooth mice, headphones, AirPods, speakers, keyboards,
// controllers + AirPlay / HDMI TVs & external audio outputs):
//   • Instant left-side device icon + right-side battery % / Bluetooth indicator on the notch wings
//     the moment a device starts connecting, morphing smoothly into a Liquid Glass Connected card.
//   • Reads battery from both IOBluetoothDevice and IOKit HID (so mice, keyboards & controllers show %).

import AppKit
import SwiftUI
import IOBluetooth
import CoreBluetooth
import IOKit
import Observation

struct BTDevice: Identifiable, Equatable {
    enum Kind: Equatable { case airpods, airpodsPro, airpodsMax, beats, headphones, speaker, tv, keyboard, mouse, trackpad, gamepad, other }
    let id: String
    var name: String
    var kind: Kind
    var connected: Bool
    var single: Int?
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var transportLabel: String = "Bluetooth"

    var symbol: String {
        switch kind {
        case .airpods: return "airpods"
        case .airpodsPro: return "airpodspro"
        case .airpodsMax: return "airpodsmax"
        case .beats: return "beats.headphones"
        case .headphones: return "headphones"
        case .speaker: return "hifispeaker.fill"
        case .tv: return "tv.fill"
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse.fill"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        case .gamepad: return "gamecontroller.fill"
        case .other: return "dot.radiowaves.left.and.right"
        }
    }

    var transportSymbol: String {
        let low = transportLabel.lowercased()
        if low.contains("airplay") { return "airplayaudio" }
        if low.contains("hdmi") || low.contains("display") { return "tv.fill" }
        if low.contains("usb") || low.contains("wired") || low.contains("audio") { return "cable.connector" }
        return "dot.radiowaves.left.and.right"
    }

    var isAudio: Bool { [.airpods, .airpodsPro, .airpodsMax, .beats, .headphones, .speaker, .tv].contains(kind) }
    var isEarbuds: Bool { [.airpods, .airpodsPro].contains(kind) }
    var hasBattery: Bool { single != nil || left != nil || right != nil || caseLevel != nil }
    /// The lowest reported level — the one that matters.
    var lowest: Int? { [single, left, right].compactMap { $0 }.min() }

    static func kind(name: String, major: BluetoothDeviceClassMajor = 0, minor: BluetoothDeviceClassMinor = 0) -> Kind {
        let n = name.lowercased()
        if n.contains("airpods max") { return .airpodsMax }
        if n.contains("airpods pro") { return .airpodsPro }
        if n.contains("airpods") { return .airpods }
        if n.contains("beats") || n.contains("powerbeats") { return .beats }
        if n.contains("apple tv") || n.contains(" tv") || n.hasSuffix("tv") || n.contains("bravia") || n.contains("oled") || n.contains("qled") || n.contains("roku") || n.contains("chromecast") || n.contains("display") || n.contains("monitor") || n.contains("projector") {
            return .tv
        }
        if n.contains("homepod") || n.contains("soundbar") || n.contains("speaker") || n.contains("jbl") || n.contains("sonos") || n.contains("bose") && !n.contains("quietcomfort") && !n.contains("headphone") && !n.contains("earbud") {
            return .speaker
        }
        if n.contains("headphone") || n.contains("headset") || n.contains("earbud") || n.contains("buds") || n.contains("wh-1000") || n.contains("wf-1000") || n.contains("quietcomfort") || n.contains("xm4") || n.contains("xm5") {
            return .headphones
        }
        if n.contains("keyboard") || n.contains("keychron") || n.contains("hhkb") { return .keyboard }
        if n.contains("trackpad") { return .trackpad }
        if n.contains("mouse") || n.contains("mx master") || n.contains("mx anywhere") || n.contains("mx vertical") || n.contains("deathadder") || n.contains("viper") || n.contains("superlight") || n.contains("g pro") || n.contains("logi") {
            return .mouse
        }
        if n.contains("controller") || n.contains("dualsense") || n.contains("dualshock") || n.contains("xbox") || n.contains("gamepad") || n.contains("pro controller") {
            return .gamepad
        }
        if major == UInt32(kBluetoothDeviceClassMajorAudio) {
            let headset: [UInt32] = [UInt32(kBluetoothDeviceClassMinorAudioHeadset), UInt32(kBluetoothDeviceClassMinorAudioHeadphones), UInt32(kBluetoothDeviceClassMinorAudioHandsFree)]
            return headset.contains(minor) ? .headphones : .speaker
        }
        if major == UInt32(kBluetoothDeviceClassMajorPeripheral) { return .mouse }
        return .other
    }
}

@MainActor @Observable
final class DevicesModel {
    static let shared = DevicesModel()
    var devices: [BTDevice] = []
    /// Device currently showing on the compact notch wings (left device icon, right battery / Bluetooth).
    var connectingDevice: BTDevice?
    /// Most recently connected device shown in `DevicePeekRow`.
    var lastConnected: BTDevice?
    var status = "Bluetooth & connected devices appear here automatically."

    @ObservationIgnored private var wingWork: DispatchWorkItem?
    @ObservationIgnored private var lastAnnouncedName: (name: String, at: Date)?

    var connected: [BTDevice] { devices.filter(\.connected) }
    var connectedAudio: BTDevice? { connected.first(where: \.isAudio) }
    var nearbyAudio: [BTDevice] { devices.filter { !$0.connected && $0.isAudio }.prefix(3).map { $0 } }

    var cardHeight: CGFloat {
        let rows = 1 + connected.count + nearbyAudio.count
        return min(196, CGFloat(rows) * 46 + (nearbyAudio.isEmpty ? 0 : 22))
    }

    /// Shows the instant left-icon / right-battery-or-Bluetooth wing indicator on the notch,
    /// then smoothly transitions into the Liquid Glass `DevicePeekRow` card.
    func presentConnection(_ device: BTDevice, immediateWingsSeconds: Double = 1.4, peekSeconds: Double = 4.2) {
        guard P.bluetooth, !Activities.shared.privacy else { return }
        // Deduplicate back-to-back Bluetooth + CoreAudio events for the same device name within 5s.
        if let prev = lastAnnouncedName,
           prev.name.caseInsensitiveCompare(device.name) == .orderedSame,
           Date().timeIntervalSince(prev.at) < 5.0 {
            // Still upgrade battery / details if the second event carries richer info.
            lastConnected = device
            if connectingDevice != nil { connectingDevice = device }
            return
        }
        lastAnnouncedName = (device.name, Date())
        lastConnected = device
        withAnimation(Motion.pick(Motion.morph)) {
            connectingDevice = device
        }
        IslandController.shared?.revealForAlert()
        if device.isAudio { LivingLight.shared.moment(warm: false) }

        wingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(Motion.pick(Motion.morph)) {
                self.connectingDevice = nil
            }
            IslandModel.shared.showPeek(.device, seconds: peekSeconds)
        }
        wingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + immediateWingsSeconds, execute: work)
    }

    /// Updates the in-flight connecting device (e.g. once battery % arrives 1.5s after Bluetooth link-up).
    func updateConnecting(_ device: BTDevice) {
        if lastConnected?.id == device.id || lastConnected?.name.caseInsensitiveCompare(device.name) == .orderedSame {
            lastConnected = device
        }
        if connectingDevice?.id == device.id || connectingDevice?.name.caseInsensitiveCompare(device.name) == .orderedSame {
            withAnimation(Motion.pick(Motion.snappy)) {
                connectingDevice = device
            }
        }
    }

    /// Called by SystemMonitor / IslandController when a non-Bluetooth external audio output or TV/display connects.
    func announceExternalDevice(name: String, kind: BTDevice.Kind, transportLabel: String) {
        guard P.bluetooth, !Activities.shared.privacy else { return }
        // If already matched as a connected Bluetooth device, enrich with its battery instead of duplicating.
        if let bt = devices.first(where: { $0.connected && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            presentConnection(bt, immediateWingsSeconds: 1.0, peekSeconds: 4.0)
            return
        }
        let dev = BTDevice(
            id: "ext-\(name.lowercased())",
            name: name,
            kind: kind,
            connected: true,
            single: nil,
            left: nil,
            right: nil,
            caseLevel: nil,
            transportLabel: transportLabel
        )
        presentConnection(dev, immediateWingsSeconds: 1.1, peekSeconds: 4.0)
    }
}

/// Watches Bluetooth connections. IOBluetooth delivers connect/disconnect
/// events; battery levels are read from both IOBluetooth and IOKit HID.
@MainActor
final class BluetoothEngine: NSObject, CBCentralManagerDelegate {
    static let shared = BluetoothEngine()
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]
    private var timer: Timer?
    private var started = false
    private var central: CBCentralManager?

    func start() {
        guard P.bluetooth, !started else { return }
        switch CBManager.authorization {
        case .allowedAlways:
            begin()
        case .notDetermined:
            DevicesModel.shared.status = "Waiting for Bluetooth permission…"
            central = CBCentralManager(delegate: self, queue: nil, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        default:
            DevicesModel.shared.status = "Bluetooth access is off. Allow NotchFlow in System Settings → Privacy & Security → Bluetooth."
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            let engine = BluetoothEngine.shared
            if CBManager.authorization == .allowedAlways { engine.begin() }
            else if CBManager.authorization != .notDetermined { DevicesModel.shared.status = "Bluetooth access is off. Allow NotchFlow in System Settings → Privacy & Security → Bluetooth." }
            engine.central = nil
        }
    }

    private func begin() {
        guard !started else { return }
        started = true
        DevicesModel.shared.status = "Bluetooth & external devices appear here when they connect."
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
        refresh(announce: nil)
        let t = Timer(timeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { BluetoothEngine.shared.refresh(announce: nil) } }
        t.tolerance = 15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc nonisolated private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        // IOBluetooth delivers connect callbacks on `com.apple.bluetooth.iobluetooth.coordinatorQueue` (background thread).
        // Extract raw values safely and hop immediately to MainActor before touching UI / AppKit / @Observable state.
        let address = device.addressString ?? UUID().uuidString
        let name = device.name ?? "Bluetooth Device"
        let major = device.deviceClassMajor
        let minor = device.deviceClassMinor
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                BluetoothEngine.shared.handleConnected(address: address, name: name, major: major, minor: minor)
            }
        }
    }

    private func handleConnected(address: String, name: String, major: BluetoothDeviceClassMajor, minor: BluetoothDeviceClassMinor) {
        let btDevice = IOBluetoothDevice(addressString: address)
        if let btDevice, disconnectNotes[address] == nil {
            disconnectNotes[address] = btDevice.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        }
        let hidBatteries = Self.readHIDBatteries()
        let resolvedName = btDevice?.name ?? name
        let initial = BTDevice(
            id: address,
            name: resolvedName,
            kind: BTDevice.kind(name: resolvedName, major: btDevice?.deviceClassMajor ?? major, minor: btDevice?.deviceClassMinor ?? minor),
            connected: true,
            single: btDevice.flatMap { Self.level($0, "batteryPercentSingle") ?? Self.level($0, "batteryPercentCombined") }
                ?? Self.hidBattery(for: resolvedName, address: address, in: hidBatteries),
            left: btDevice.flatMap { Self.level($0, "batteryPercentLeft") },
            right: btDevice.flatMap { Self.level($0, "batteryPercentRight") },
            caseLevel: btDevice.flatMap { Self.level($0, "batteryPercentCase") },
            transportLabel: "Bluetooth"
        )
        DevicesModel.shared.presentConnection(initial, immediateWingsSeconds: 1.5, peekSeconds: 4.2)

        // Battery levels from AirPods / BLE peripherals often arrive 1–3s after link-up; refresh & enrich live.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { BluetoothEngine.shared.refresh(announce: address) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { BluetoothEngine.shared.refresh(announce: address) }
    }

    @objc nonisolated private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                BluetoothEngine.shared.handleDisconnected(address: address)
            }
        }
    }

    private func handleDisconnected(address: String) {
        disconnectNotes[address]?.unregister()
        disconnectNotes[address] = nil
        refresh(announce: nil)
    }

    private static func level(_ device: IOBluetoothDevice, _ key: String) -> Int? {
        guard device.responds(to: NSSelectorFromString(key)), let n = device.value(forKey: key) as? NSNumber else { return nil }
        let v = n.intValue
        return (1...100).contains(v) ? v : nil
    }

    /// Reads battery percentages from IOKit HID services (covers Magic Mouse/Keyboard/Trackpad, Logitech MX, gamepads, etc.).
    private static func readHIDBatteries() -> [(name: String, address: String, level: Int)] {
        var results: [(String, String, Int)] = []
        guard let matching = IOServiceMatching("AppleDeviceManagementHIDEventService") else { return results }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return results }
        defer { IOObjectRelease(iter) }

        var service = IOIteratorNext(iter)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iter) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = propsRef?.takeRetainedValue() as? [String: Any],
                  let pct = (dict["BatteryPercent"] as? NSNumber)?.intValue,
                  (1...100).contains(pct) else { continue }
            let product = (dict["Product"] as? String ?? "").lowercased()
            let addr = (dict["DeviceAddress"] as? String ?? "").lowercased().replacingOccurrences(of: "-", with: ":")
            results.append((product, addr, pct))
        }
        return results
    }

    private static func hidBattery(for name: String, address: String, in map: [(name: String, address: String, level: Int)]) -> Int? {
        let normAddr = address.lowercased().replacingOccurrences(of: "-", with: ":")
        let normName = name.lowercased()
        if !normAddr.isEmpty, let hit = map.first(where: { !$0.address.isEmpty && $0.address == normAddr }) {
            return hit.level
        }
        if !normName.isEmpty, let hit = map.first(where: { !$0.name.isEmpty && ($0.name == normName || $0.name.contains(normName) || normName.contains($0.name)) }) {
            return hit.level
        }
        return nil
    }

    func refresh(announce address: String?) {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let hidBatteries = Self.readHIDBatteries()
        let list: [BTDevice] = paired.compactMap { d in
            guard let name = d.name, let id = d.addressString else { return nil }
            if d.isConnected(), disconnectNotes[id] == nil {
                disconnectNotes[id] = d.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
            }
            let single = Self.level(d, "batteryPercentSingle")
                ?? Self.level(d, "batteryPercentCombined")
                ?? Self.hidBattery(for: name, address: id, in: hidBatteries)
            return BTDevice(id: id, name: name, kind: BTDevice.kind(name: name, major: d.deviceClassMajor, minor: d.deviceClassMinor),
                            connected: d.isConnected(),
                            single: single,
                            left: Self.level(d, "batteryPercentLeft"), right: Self.level(d, "batteryPercentRight"),
                            caseLevel: Self.level(d, "batteryPercentCase"),
                            transportLabel: "Bluetooth")
        }.sorted { ($0.connected ? 0 : 1, $0.name) < ($1.connected ? 0 : 1, $1.name) }
        let model = DevicesModel.shared
        if model.devices != list { model.devices = list }
        if let address, let device = list.first(where: { $0.id == address && $0.connected }) {
            model.updateConnecting(device)
        }
    }

    func connect(_ id: String) {
        guard let device = IOBluetoothDevice(addressString: id) else { return }
        DevicesModel.shared.status = "Connecting to \(device.name ?? "device")…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = device.openConnection()
            Task { @MainActor in
                DevicesModel.shared.status = result == kIOReturnSuccess ? "Connected." : "Couldn't connect. Is it nearby and switched on?"
                BluetoothEngine.shared.refresh(announce: nil)
            }
        }
    }

    func disconnect(_ id: String) {
        guard let device = IOBluetoothDevice(addressString: id) else { return }
        device.closeConnection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { BluetoothEngine.shared.refresh(announce: nil) }
    }
}

// MARK: - Views

/// A ring that fills with the battery level. Red when low, green when charging.
struct BatteryRing: View {
    var level: Int?
    var symbol: String
    var label: String? = nil
    var charging = false
    var size: CGFloat = 40
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().inset(by: 2).stroke(Color.white.opacity(0.12), lineWidth: 3.5)
                if let level {
                    Circle().inset(by: 2).trim(from: 0, to: CGFloat(level) / 100)
                        .stroke(tint(level), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: symbol).font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(Ink.primary)
            }
            .frame(width: size, height: size)
            Text(level.map { "\($0)%" } ?? (label ?? "—")).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                .foregroundStyle(level == nil ? Ink.tertiary : Ink.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label ?? "") battery \(level.map { "\($0) percent" } ?? "unknown")")
    }
    private func tint(_ level: Int) -> Color {
        if charging { return Ink.focus }
        if level <= 20 { return .red }
        return level <= 40 ? .orange : Ink.focus
    }
}

/// Liquid Glass peek shown when ANY device connects (mouse, headphones, AirPods, speaker, TV, keyboard, etc.).
struct DevicePeekRow: View {
    var ns: Namespace.ID? = nil
    var body: some View {
        if let d = DevicesModel.shared.lastConnected {
            HStack(spacing: Space.m) {
                Image(systemName: d.symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Ink.primary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(d.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 5) {
                        Circle().fill(Ink.focus).frame(width: 5.5, height: 5.5)
                        Text("Connected · \(d.transportLabel)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Ink.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if d.isEarbuds && (d.left != nil || d.right != nil) {
                    HStack(spacing: 10) {
                        MiniRing(level: d.left, label: "L")
                        MiniRing(level: d.right, label: "R")
                        if d.caseLevel != nil { MiniRing(level: d.caseLevel, label: "Case") }
                    }
                } else if let level = d.single ?? d.lowest {
                    MiniRing(level: level, label: nil)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: d.transportSymbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(red: 0.42, green: 0.74, blue: 1.0))
                        Text("Connected")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(Ink.focus)
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Capsule().fill(Ink.focus.opacity(0.14)))
                    .overlay(Capsule().strokeBorder(Ink.focus.opacity(0.28), lineWidth: 0.6))
                }
            }
        }
    }
}

private struct MiniRing: View {
    var level: Int?
    var label: String?
    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.14), lineWidth: 2.5)
                Circle().trim(from: 0, to: CGFloat(level ?? 0) / 100)
                    .stroke((level ?? 100) <= 20 ? Color.red : Ink.focus, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                if let label { Text(label == "Case" ? "C" : label).font(.system(size: 8.5, weight: .bold)).foregroundStyle(Ink.secondary) }
            }
            .frame(width: 22, height: 22)
            Text(level.map { "\($0)%" } ?? "—").font(.system(size: 10.5, weight: .semibold, design: .rounded)).monospacedDigit().fixedSize()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label ?? "Battery") \(level.map { "\($0) percent" } ?? "unknown")")
    }
}

struct DevicesCard: View {
    /// Asking macOS for this can take a moment, so it is asked once.
    private static let macName = Host.current().localizedName ?? "This Mac"
    var body: some View {
        let model = DevicesModel.shared
        let sys = SystemModel.shared
        ScrollView(showsIndicators: false) {
            VStack(spacing: 4) {
                DeviceRow(symbol: "laptopcomputer", name: Self.macName,
                          detail: sys.plugged ? (sys.charging ? "Charging" : "Connected to power") : "On battery") {
                    if sys.hasBattery { LevelPill(level: sys.batteryLevel, charging: sys.plugged) }
                }
                ForEach(model.connected) { d in
                    DeviceRow(symbol: d.symbol, name: d.name, detail: d.isAudio ? "Connected · audio" : "Connected") {
                        HStack(spacing: 6) {
                            if d.isEarbuds && (d.left != nil || d.right != nil) {
                                LevelPill(level: d.left, label: "L"); LevelPill(level: d.right, label: "R")
                                if d.caseLevel != nil { LevelPill(level: d.caseLevel, label: "Case") }
                            } else if let level = d.single ?? d.lowest { LevelPill(level: level) }
                            Button { BluetoothEngine.shared.disconnect(d.id) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.secondary) }
                                .buttonStyle(IconButtonStyle(size: 22)).help("Disconnect")
                        }
                    }
                }
                if !model.nearbyAudio.isEmpty {
                    HStack {
                        Text("Other devices").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.tertiary)
                        Spacer()
                    }.padding(.top, 4).padding(.leading, 8)
                    ForEach(model.nearbyAudio) { d in
                        DeviceRow(symbol: d.symbol, name: d.name, detail: "Not connected", dimmed: true) {
                            Button("Connect") { BluetoothEngine.shared.connect(d.id) }.buttonStyle(ChipButtonStyle())
                        }
                    }
                }
            }
        }
    }
}

private struct DeviceRow<Accessory: View>: View {
    var symbol: String
    var name: String
    var detail: String
    var dimmed = false
    @ViewBuilder var accessory: () -> Accessory
    @State private var hover = false
    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(width: 32, height: 32)
                .background(Circle().fill(Ink.fill))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 11)).foregroundStyle(Ink.tertiary)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .opacity(dimmed ? 0.85 : 1)
        .padding(.horizontal, 8).frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hover ? Ink.fill : .clear))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.14), value: hover)
    }
}

struct LevelPill: View {
    var level: Int?
    var label: String? = nil
    var charging = false
    var body: some View {
        HStack(spacing: 4) {
            if let label { Text(label).foregroundStyle(Ink.tertiary) }
            if label == nil {
                Image(systemName: charging ? "bolt.fill" : batteryGlyph).font(.system(size: 11)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(charging ? Ink.focus : (low ? Color.red : Ink.secondary))
            }
            Text(level.map { "\($0)%" } ?? "—").monospacedDigit().foregroundStyle(low && label != nil ? Color.red : Ink.primary)
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Ink.fill))
        .fixedSize()
    }
    private var low: Bool { (level ?? 100) <= 20 }
    private var batteryGlyph: String {
        switch level ?? 100 {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
