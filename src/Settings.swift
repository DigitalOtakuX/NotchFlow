// Settings window, laid out like System Settings: a sidebar of panes, each a
// grouped form.

import AppKit
import SwiftUI
import ServiceManagement

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, island, agents, media, today, devices, drop, clipboard, notes, privacy, lockScreen, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .island: return "Island"
        case .agents: return "AI Dock & Convert"
        case .media: return "Now Playing"
        case .today: return "Today & Alerts"
        case .devices: return "Devices"
        case .drop: return "Drop"
        case .clipboard: return "Clipboard & Undo"
        case .notes: return "Notes"
        case .privacy: return "Privacy"
        case .lockScreen: return "Lock Screen"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .island: return "capsule.fill"
        case .agents: return "terminal.fill"
        case .media: return "play.fill"
        case .today: return "calendar"
        case .devices: return "headphones"
        case .drop: return "paperplane.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .notes: return "square.and.pencil"
        case .privacy: return "hand.raised.fill"
        case .lockScreen: return "lock.fill"
        case .about: return "info.circle.fill"
        }
    }
    var tint: Color {
        switch self {
        case .general: return .gray
        case .island: return Color(white: 0.15)
        case .agents: return .teal
        case .media: return .pink
        case .today: return .red
        case .devices: return .blue
        case .drop: return .cyan
        case .clipboard: return .orange
        case .notes: return .yellow
        case .privacy: return .indigo
        case .lockScreen: return .purple
        case .about: return .gray
        }
    }
}

struct SettingsRoot: View {
    static var initialPane: SettingsPane = .general
    @State private var pane: SettingsPane? = SettingsRoot.initialPane
    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section { ForEach([SettingsPane.general, .island]) { row($0) } }
                Section("Workflow") { ForEach([SettingsPane.agents, .media, .today, .devices, .drop, .clipboard, .notes]) { row($0) } }
                Section { ForEach([SettingsPane.privacy, .lockScreen, .about]) { row($0) } }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(210)
        } detail: {
            Group {
                switch pane ?? .general {
                case .general: GeneralPane()
                case .island: IslandPane()
                case .agents: AgentsPane()
                case .media: MediaPane()
                case .today: TodayPane()
                case .devices: DevicesPane()
                case .drop: DropPane()
                case .clipboard: ClipboardPane()
                case .notes: NotesPane()
                case .privacy: PrivacyPane()
                case .lockScreen: LockPane()
                case .about: AboutPane()
                }
            }
            .navigationTitle((pane ?? .general).title)
        }
        .frame(minWidth: 760, minHeight: 540)
    }

    private func row(_ item: SettingsPane) -> some View {
        Label {
            Text(item.title)
        } icon: {
            Image(systemName: item.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(item.tint.gradient))
        }
        .tag(item)
    }
}

struct PaneHeader: View {
    var pane: SettingsPane
    var detail: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: pane.symbol).font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(pane.tint.gradient))
            Text(pane.title).font(.system(size: 17, weight: .bold))
            Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}

private struct AccessibilityRow: View {
    var reason: String
    @State private var trusted = AXIsProcessTrusted()
    var body: some View {
        LabeledContent {
            if trusted { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else {
                Button("Open Settings…") {
                    _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Accessibility")
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in trusted = AXIsProcessTrusted() }
    }
}

// MARK: General

private struct GeneralPane: View {
    @AppStorage("preferredDisplay") private var display = "automatic"
    @AppStorage("alwaysVisible") private var alwaysVisible = false
    @AppStorage("haptics") private var haptics = true
    @State private var launch = SMAppService.mainApp.status == .enabled
    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 62, height: 62)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NotchFlow").font(.system(size: 20, weight: .bold))
                        Text("The island for your Mac. Music, focus, files and what's next, right where you look.").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Toggle("Open NotchFlow at login", isOn: $launch)
                    .onChange(of: launch) { _, value in AppDelegate.shared?.syncLaunchAtLogin(value); launch = SMAppService.mainApp.status == .enabled }
                Toggle("Gentle trackpad feedback", isOn: $haptics)
            }
            Section("Display") {
                Picker("Show the island on", selection: $display) {
                    Text("Automatic (built-in display)").tag("automatic")
                    ForEach(NSScreen.screens, id: \.self) { screen in
                        Text(screen.localizedName).tag(String(IslandController.displayID(screen)))
                    }
                }
                .onChange(of: display) { _, _ in IslandController.shared?.layout() }
                Toggle("Stay visible over full-screen apps", isOn: $alwaysVisible)
                    .onChange(of: alwaysVisible) { _, _ in IslandController.shared?.scheduleFullscreenCheck() }
            }
            Section("Keyboard") {
                LabeledContent("Open or close the island") { Text("⌃⌥Space").monospaced() }
                LabeledContent("Voice AI (hold to speak / toggle)") { Text("⌥⌘  /  ⌃⌥S").monospaced() }
                LabeledContent("Circle anything on screen to ask AI") { Text("⌃⌥A").monospaced() }
                LabeledContent("Clipboard history") { Text("⌃⌥V").monospaced() }
                LabeledContent("Undo the last thing you closed or moved") { Text("⌃⌥Z").monospaced() }
                LabeledContent("Floating note") { Text("⌃⌥N").monospaced() }
                LabeledContent("Privacy mode") { Text("⌃⌥P").monospaced() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Island

private struct IslandPane: View {
    @AppStorage("hoverExpand") private var hover = true
    @AppStorage("idleClock") private var clock = false
    @AppStorage("trackPeek") private var peek = true
    @AppStorage("gestures") private var gestures = true
    @AppStorage("livingLight") private var light = true
    @AppStorage("livingLightPower") private var lightPower = true
    @AppStorage("livingLightLocked") private var lightLocked = true
    @AppStorage("livingLightDark") private var lightDark = false
    @AppStorage("livingLightWake") private var lightWake = true
    @AppStorage("livingLightMoments") private var lightMoments = true
    @AppStorage("idleMeeting") private var meeting = true
    @AppStorage("tips") private var tips = false
    @AppStorage("spacesTab") private var spaces = false
    @AppStorage("spacesDrag") private var spacesDrag = true
    @AppStorage("spacesPictures") private var spacesPictures = false
    @AppStorage("wakeStyle") private var wakeStyle = WakeStyle.silk.rawValue
    @State private var style = P.style
    @AppStorage("glassClarity") private var glassClarity = 0.58
    @AppStorage("compactIsland") private var compact = true
    @AppStorage("restingWidthScale") private var restingWidthScale = 1.0
    var body: some View {
        Form {
            Section("Style") {
                HStack(spacing: 12) {
                    ForEach(IslandStyle.allCases) { s in
                        StyleOption(style: s, selected: style == s) {
                            style = s
                            IslandModel.shared.setStyle(s)
                            IslandController.shared?.layout()
                            IslandController.shared?.open(IslandModel.shared.tab, pinned: false)
                        }
                    }
                }
                .padding(.vertical, 6)
                Picker("Size when open", selection: $compact) { Text("DynamicBar").tag(true); Text("Wide").tag(false) }
                    .pickerStyle(.segmented)
                    .onChange(of: compact) { _, on in
                        withAnimation(Motion.pick(Motion.morph)) { IslandModel.shared.compact = on }
                        IslandController.shared?.open(IslandModel.shared.tab, pinned: false)
                    }
                if style == .glass || style == .floating {
                    LabeledContent("Liquid Glass clarity") {
                        HStack {
                            Text("Smoky").font(.caption).foregroundStyle(.secondary)
                            Slider(value: $glassClarity, in: 0...1, step: 0.05)
                                .frame(width: 140)
                            Text("Clear").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onChange(of: glassClarity) { _, value in
                        withAnimation(Motion.pick(Motion.snappy)) { IslandModel.shared.glassClarity = value }
                    }
                }
            }
            Section("When it's closed") {
                LabeledContent("Width") {
                    HStack {
                        Slider(value: $restingWidthScale, in: 0...1, step: 0.05)
                            .frame(width: 160)
                        Text("\(Int(restingWidthScale * 100))%").monospacedDigit()
                    }
                }
                .onChange(of: restingWidthScale) { _, value in
                    withAnimation(Motion.pick(Motion.morph)) {
                        IslandModel.shared.restingWidthScale = value
                    }
                }
                Text("Narrower settings may cut short what it shows beside the notch. The notch itself can't get smaller, and the open island stays the same.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Behaviour") {
                Picker("Open it by", selection: $hover) {
                    Text("Resting the pointer on it").tag(true)
                    Text("Clicking it").tag(false)
                }
                Toggle("Peek when a new song starts", isOn: $peek)
                Toggle("Two-finger swipes (skip songs, open, close)", isOn: $gestures)
                Toggle("Show the next meeting when it's within half an hour", isOn: $meeting)
                Toggle("Show a tip now and then", isOn: $tips)
            }
            Section("Desktops") {
                Toggle("Show my desktops in the island", isOn: $spaces)
                    .onChange(of: spaces) { _, on in if !on, IslandModel.shared.tab == .spaces { IslandModel.shared.tab = .media }; WindowDrag.shared.sync() }
                if spaces {
                    Toggle("Drag a window to the notch to take it to another desktop", isOn: $spacesDrag)
                        .onChange(of: spacesDrag) { _, _ in WindowDrag.shared.sync() }
                    Toggle("Show a small picture of each desktop", isOn: $spacesPictures)
                        .onChange(of: spacesPictures) { _, on in if on, !SpacePictures.allowed { SpacePictures.ask() }; SpacesModel.shared.look() }
                    AccessibilityRow(reason: "Lets the Desktops tab change desktop.")
                    Text("While this is on, NotchFlow notices when you press and drag, so it can tell you're carrying a window to the notch. Off, it doesn't listen at all. Pictures need Screen Recording. They stay in memory on this Mac, and show each desktop as you last saw it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Living light") {
                Toggle("Let the screen react to your Mac", isOn: $light)
                    .onChange(of: light) { _, on in if on { LivingLight.shared.prepare() } else { LivingLight.shared.finish() } }
                if light {
                    Toggle("Plugging in and unplugging", isOn: $lightPower)
                    if lightPower {
                        Toggle("Charging on the lock screen", isOn: $lightLocked)
                        if lightLocked { Toggle("Light up a dark screen to show it, then turn it off again", isOn: $lightDark) }
                    }
                    Toggle("Waking and unlocking", isOn: $lightWake)
                    if lightWake {
                        Picker("Wake animation", selection: $wakeStyle) {
                            ForEach(WakeStyle.allCases, id: \.rawValue) { Text($0.name).tag($0.rawValue) }
                            Divider()
                            Text("Take turns").tag("rotate")
                        }
                    }
                    Toggle("Headphones connecting and low battery", isOn: $lightMoments)
                    HStack {
                        Button("Preview charging") { LivingLight.shared.previewPower() }.disabled(!lightPower)
                        Button("Preview waking") { LivingLight.shared.previewWake() }.disabled(!lightWake)
                    }
                }
                Text("Light runs from your charger into the island, and the dark clears when you come back. Charging stays out of full-screen apps. Reduce Motion swaps both for a soft glow.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Macs without a notch") {
                Toggle("Show the time when nothing's happening", isOn: $clock)
                Text("NotchFlow draws a virtual notch in the same place, so it always feels like part of the display.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// A small live drawing of each island style.
private struct StyleOption: View {
    let style: IslandStyle
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    LinearGradient(colors: [Color(red: 0.35, green: 0.42, blue: 0.75), Color(red: 0.75, green: 0.45, blue: 0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Rectangle().fill(Color.white.opacity(0.25)).frame(height: 9)
                    preview
                }
                .frame(width: 150, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(hover ? 0.25 : 0.1), lineWidth: selected ? 2.5 : 1))
                VStack(spacing: 1) {
                    Text(style.title).font(.system(size: 12, weight: .semibold))
                    Text(style.detail).font(.system(size: 10.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(width: 150)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .scaleEffect(hover && !selected ? 1.02 : 1)
        .animation(Motion.snappy, value: hover)
    }

    @ViewBuilder private var preview: some View {
        switch style {
        case .notch:
            IslandShape(flare: 3, radius: 9).fill(Color.black).frame(width: 96, height: 30)
                .overlay(alignment: .top) { HStack { Circle().fill(.pink).frame(width: 7, height: 7); Spacer(); Capsule().fill(.mint).frame(width: 9, height: 4) }.padding(.horizontal, 10).padding(.top, 4) }
        case .glass:
            IslandShape(flare: 3, radius: 12).fill(Color.black.opacity(0.45)).background(.ultraThinMaterial, in: IslandShape(flare: 3, radius: 12))
                .overlay(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center).clipShape(IslandShape(flare: 3, radius: 12)))
                .frame(width: 110, height: 52)
        case .floating:
            Capsule().fill(Color.black.opacity(0.5)).background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.6))
                .frame(width: 92, height: 14).padding(.top, 3)
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
        }
    }
}

// MARK: Now Playing

private struct MediaPane: View {
    @AppStorage("showMediaVisualizer") private var showVisualizer = true
    @AppStorage("liveAudioSpectrum") private var liveSpectrum = true
    @AppStorage("stillBrowserVisualizer") private var stillInBrowsers = false
    @AppStorage("ignoreBrowserMedia") private var ignoreBrowserMedia = true
    @AppStorage("hudVolume") private var volume = true
    @AppStorage("hudBrightness") private var brightness = true
    @AppStorage("hudBattery") private var battery = true
    var body: some View {
        @Bindable var island = IslandModel.shared
        Form {
            Section { PaneHeader(pane: .media, detail: "Works with Music, Spotify, Podcasts, browsers and most players. The island shows which app is playing.") }
            Section("Audio visualizer") {
                Toggle("Show audio visualizer", isOn: $showVisualizer)
                    .onChange(of: showVisualizer) { _, _ in AudioSpectrum.shared.sync(playing: MediaModel.shared.playing && MediaModel.shared.active) }
                Toggle("React live to bass & audio spectrum", isOn: $liveSpectrum)
                    .disabled(!showVisualizer)
                    .onChange(of: liveSpectrum) { _, _ in AudioSpectrum.shared.sync(playing: MediaModel.shared.playing && MediaModel.shared.active) }
                if showVisualizer && liveSpectrum {
                    LabeledContent("Live audio") {
                        HStack(spacing: 8) {
                            Text(AudioSpectrum.shared.status).foregroundStyle(AudioSpectrum.shared.hasLiveSignal ? .green : .secondary)
                            if !AudioSpectrum.shared.hasLiveSignal {
                                Button("Privacy Settings…") { AudioSpectrum.shared.openSystemAudioSettings() }
                            }
                        }
                    }
                }
                Toggle("Keep bars still in browsers", isOn: $stillInBrowsers)
                    .disabled(!showVisualizer)
                Text("Uses Apple's native CoreAudio Process Tap while music plays so the bars pump directly with the bass, vocals, and treble (0% CPU when paused). macOS asks for System Audio Recording permission once.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Browser playback") {
                Toggle("Ignore browser audio completely (music apps only)", isOn: $ignoreBrowserMedia)
                    .onChange(of: ignoreBrowserMedia) { _, _ in MediaEngine.shared.resync() }
                Toggle("Hide browser playback in the compact island", isOn: $island.hideBrowserPlayback)
                    .disabled(ignoreBrowserMedia)
                Text("When enabled, browser tabs (YouTube, Chrome, Safari, etc.) are ignored so Now Playing only shows dedicated music apps like Spotify and Apple Music.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Show in the island") {
                Toggle("Volume", isOn: $volume)
                Toggle("Display brightness", isOn: $brightness)
                Toggle("Charging", isOn: $battery)
                Text("These appear alongside macOS's own indicators; NotchFlow doesn't replace them.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Connection") {
                LabeledContent("Status") { Text(MediaModel.shared.error ?? (MediaModel.shared.active ? "Playing from \(MediaModel.shared.appName)" : "Ready")).foregroundStyle(.secondary) }
                Button("Reconnect") { MediaEngine.shared.retry() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Today & Alerts

private struct TodayPane: View {
    @AppStorage("showCalendar") private var calendar = true
    @AppStorage("mirrorBanners") private var mirror = true
    @AppStorage("dismissMacBanners") private var dismissMacBanners = true
    @AppStorage("allowLocalAlerts") private var local = false
    @AppStorage("iphoneActivities") private var iphone = true
    @AppStorage("clearShelf") private var clearShelf = true
    @AppStorage("autoCaptureScreenshots") private var autoCaptureScreenshots = true
    @AppStorage("autoCaptureDownloads") private var autoCaptureDownloads = true
    var body: some View {
        let cal = CalendarModel.shared, live = LiveCenter.shared
        Form {
            Section { PaneHeader(pane: .today, detail: "Your next meeting with a one-click Join, alarms, iPhone Live Activities, and alerts that matter.") }
            Section("Up Next") {
                Toggle("Show my next meeting", isOn: $calendar).onChange(of: calendar) { _, _ in CalendarEngine.shared.refresh() }
                LabeledContent("Calendar") { Text(cal.status).foregroundStyle(.secondary).lineLimit(3) }
                if !cal.connected {
                    Button(cal.denied ? "Open Privacy Settings…" : "Connect Calendar…") {
                        if cal.denied, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                        else { CalendarEngine.shared.connect() }
                    }
                }
                LabeledContent {
                    Button("Add Account…") { CalendarEngine.addAccount() }
                } label: {
                    Text("Use Google Calendar")
                    Text("If the account is already added with Calendars on, use Connect Calendar. Otherwise choose Google, sign in, and leave Calendars on.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Toggle("Show iPhone Live Activities", isOn: $iphone)
                AccessibilityRow(reason: "Lets NotchFlow read the Live Activities macOS shows in the menu bar.")
            } header: {
                Text("iPhone Live Activities")
            } footer: {
                Text("Rides, deliveries, scores and timers from your iPhone appear in the island when macOS shows them on this Mac (iPhone Mirroring set up). Best effort — macOS has no public API for this.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Alerts") {
                LabeledContent("macOS notifications") { Text(live.permission).foregroundStyle(.secondary).lineLimit(2) }
                Button("Turn On Notifications…") { live.enableNotifications() }
                Toggle("Show macOS notifications in the notch", isOn: $mirror)
                if mirror {
                    Toggle("Auto-dismiss right-side macOS banners", isOn: $dismissMacBanners)
                    Text(live.bridgeStatus).font(.caption).foregroundStyle(.secondary)
                    if !live.bannerApps.isEmpty {
                        DisclosureGroup("Choose which apps") {
                            ForEach(live.bannerApps, id: \.self) { app in
                                Toggle(app, isOn: Binding(get: { !live.mutedApps.contains(app) }, set: { live.mute(app, !$0) }))
                            }
                        }
                    }
                }
                Toggle("Allow Shortcuts to post alerts and activities", isOn: $local)
                if local {
                    Text("notchflow://notify?title=…&body=…   ·   notchflow://activity?id=…&title=…&detail=…&progress=0.5").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button("Test 5s Notch Notification") { live.post(title: "New message", detail: "Appears for 5s with a close button, then waits in Notifications.", kind: "notification", app: "Messages", notify: false) }
                    Button("Ring an alarm in 10 seconds") { live.setAlarm(Date().addingTimeInterval(10)) }.disabled(live.alarmDate != nil || live.alarmRinging)
                }
            }
            Section("Shelf") {
                Toggle("Add new screenshots to the Shelf automatically", isOn: $autoCaptureScreenshots)
                    .onChange(of: autoCaptureScreenshots) { _, _ in ScreenshotWatcher.shared.sync() }
                Toggle("Add completed downloads to the Shelf automatically", isOn: $autoCaptureDownloads)
                    .onChange(of: autoCaptureDownloads) { _, _ in ScreenshotWatcher.shared.sync() }
                Toggle("Clear the shelf after an hour", isOn: $clearShelf)
                Text("Watches your macOS screenshot folder and ~/Downloads so new screenshots and finished downloads pop into the notch ready to inspect, open, drag out, or copy-paste.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Devices

private struct DevicesPane: View {
    @AppStorage("bluetoothCards") private var enabled = true
    var body: some View {
        let model = DevicesModel.shared
        Form {
            Section { PaneHeader(pane: .devices, detail: "When AirPods or other Bluetooth devices connect, the island shows them with their battery. Click the battery in the island for all your devices.") }
            Section {
                Toggle("Show devices when they connect", isOn: $enabled).onChange(of: enabled) { _, v in if v { BluetoothEngine.shared.start() } }
            }
            Section("Connected") {
                if model.connected.isEmpty { Text("Nothing connected right now.").foregroundStyle(.secondary) }
                ForEach(model.connected) { d in
                    LabeledContent {
                        Text([d.left.map { "L \($0)%" }, d.right.map { "R \($0)%" }, d.caseLevel.map { "Case \($0)%" }, d.single.map { "\($0)%" }].compactMap { $0 }.joined(separator: "  ·  "))
                            .foregroundStyle(.secondary).monospacedDigit()
                    } label: { Label(d.name, systemImage: d.symbol) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Clipboard

private struct ClipboardPane: View {
    @AppStorage("clipboardHistory") private var enabled = true
    @AppStorage("clipWords") private var words = true
    @AppStorage("clipLinkPreviews") private var previews = true
    @AppStorage("clipSources") private var sources = false
    @AppStorage("clipsTab") private var tab = false
    @AppStorage("undoHistory") private var undo = true
    @AppStorage("historyHours") private var hours = 24.0
    var body: some View {
        Form {
            Section { PaneHeader(pane: .clipboard, detail: "What you copied, closed and moved, ready to bring back. ⌃⌥V opens your copies. The Undo tab in the island has the rest.") }
            Section {
                Toggle("Keep clipboard history", isOn: $enabled)
                Toggle("Show my latest copies in the island", isOn: $tab).disabled(!enabled)
                    .onChange(of: tab) { _, on in if !on, IslandModel.shared.tab == .clips { IslandModel.shared.tab = .media } }
                Toggle("Find words inside copied images", isOn: $words).disabled(!enabled)
                Toggle("Preview copied links", isOn: $previews).disabled(!enabled)
                Toggle("Remember where copies came from", isOn: $sources).disabled(!enabled)
                Button("Open Clipboard History (⌃⌥V)") { ClipboardController.shared.show() }
                AccessibilityRow(reason: "Lets NotchFlow paste for you, and see page titles and file names for copies. Without it, clips are copied and you press ⌘V.")
            } header: { Text("Copies") } footer: {
                Text("When you select a copied link, NotchFlow visits it to show the page or play a few quiet seconds of the video. It never signs in, keeps no cookies, and waits for your click on links that look private. Where a copy came from is kept with the copy, only on this Mac. Private browser windows are left out when NotchFlow can tell.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Remember what I close and move", isOn: $undo).onChange(of: undo) { _, _ in RecentsModel.shared.sync() }
            } header: { Text("Undo") } footer: {
                Text("⌃⌥Z reopens the last app you quit, or puts back the last file you moved, renamed or trashed in Finder. It works for your Desktop, Documents, Downloads, Pictures, Music, Movies and iCloud Drive.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Picker("Keep for", selection: $hours) { Text("24 hours").tag(24.0); Text("7 days").tag(168.0); Text("30 days").tag(720.0) }
                    .onChange(of: hours) { _, _ in RecentsModel.shared.prune(); ClipboardModel.shared.prune() }
                LabeledContent("Saved now") { Text("\(ClipboardModel.shared.items.count) copies, \(RecentsModel.shared.actions.count) to undo").foregroundStyle(.secondary) }
                Button("Clear Everything (Keep Pinned)", role: .destructive) { ClipboardModel.shared.clear(keepPinned: true); RecentsModel.shared.clear() }
            } header: { Text("Your history") } footer: {
                Text("Stored only on this Mac. Undo keeps names and places, never what's inside a file. Passwords from 1Password, Bitwarden, Passwords and anything marked private are never saved, and nothing is recorded while Privacy is on. Pinned copies stay until you delete them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Notes

private struct NotesPane: View {
    @AppStorage("notesStart") private var start = "new"
    var body: some View {
        let m = NotesModel.shared
        Form {
            Section { PaneHeader(pane: .notes, detail: "A small floating note you can open over anything. Type, or paste a picture.") }
            Section {
                Button("Open a Note (⌃⌥N)") { NoteWindow.shared.show() }
                Picker("Start with", selection: $start) { Text("A new note").tag("new"); Text("My last note").tag("last") }
            } footer: {
                Text("If you close the note and come back within five minutes, you carry on where you were.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Save to Apple Notes", isOn: Binding(get: { m.connected }, set: { $0 ? m.connect() : m.disconnect() }))
                if m.refused { Button("Allow in System Settings…") { m.openPermission() } }
            } header: { Text("Apple Notes") } footer: {
                Text("New notes go to your Notes app, and you can open your existing ones from the side panel. macOS asks once. Notes with checklists, tables, scans or sharing open in Apple Notes instead, so nothing in them is lost. Without this, notes stay in NotchFlow on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Privacy

private struct PrivacyPane: View {
    @AppStorage("autoPrivacyShare") private var share = true
    @AppStorage("autoPrivacyMirror") private var mirror = true
    @AppStorage("autoPrivacyCamera") private var camera = false
    var body: some View {
        Form {
            Section { PaneHeader(pane: .privacy, detail: "Privacy hides song titles, notes, meetings and alerts, and pauses clipboard history. NotchFlow can turn it on for you.") }
            Section {
                LockToggle(title: "Lock clipboard history", place: .clips)
                LockToggle(title: "Lock notes", place: .notes)
            } header: { Text("Touch ID") } footer: {
                Text("Asks for Touch ID or your Mac's password before opening them. One yes lasts five minutes, or until your Mac locks. macOS does the check; NotchFlow never sees your fingerprint or password.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Turn Privacy on automatically when") {
                Toggle("My screen is being shared or watched", isOn: $share)
                Toggle("I'm presenting (display mirroring)", isOn: $mirror)
                Toggle("My camera is on", isOn: $camera)
            }
            Section {
                LabeledContent("Right now") {
                    Text(Activities.shared.privacy ? (PrivacyGuard.shared.reason.map { "On · \($0)" } ?? "On") : "Off").foregroundStyle(.secondary)
                }
                Button(Activities.shared.privacy ? "Turn Privacy Off" : "Turn Privacy On") {
                    PrivacyGuard.shared.manualToggle(); withAnimation { Activities.shared.privacy.toggle() }
                }
            } footer: {
                Text("Screen sharing is detected for macOS Screen Sharing and Zoom, Webex and Teams screen shares. Browser-based sharing may not be detected — use ⌃⌥P.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LockToggle: View {
    let title: String, place: Unlock.Place
    @State private var on: Bool
    init(title: String, place: Unlock.Place) { self.title = title; self.place = place; _on = State(initialValue: place.on) }
    var body: some View {
        Toggle(title, isOn: Binding(get: { on }, set: { want in Unlock.shared.set(place, on: want) { on = $0 } }))
    }
}

// MARK: Lock Screen

private struct LockPane: View {
    @AppStorage("lockCards") private var enabled = true
    @AppStorage("lockTitles") private var titles = true
    var body: some View {
        Form {
            Section { PaneHeader(pane: .lockScreen, detail: "See what's playing and control it without unlocking. When nothing is playing, you'll see your focus timer or alarm.") }
            Section {
                Toggle("Show NotchFlow on the lock screen", isOn: $enabled).onChange(of: enabled) { _, _ in LockCards.shared.reconcile() }
                Toggle("Show song titles", isOn: $titles).disabled(!enabled)
                LabeledContent("Status") { Text(LockCards.shared.status).foregroundStyle(.secondary) }
                Button("Preview on the desktop") { LockCards.shared.preview() }
            } footer: {
                Text("Uses a private macOS window layer, so a future update could turn it off. NotchFlow never touches your password or sign-in.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: About

private struct AboutPane: View {
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
            Text("NotchFlow").font(.system(size: 28, weight: .bold))
            Text("Version \(Self.version)").foregroundStyle(.secondary)
            Text("A clean Liquid Glass notch hub for macOS — Now Playing, Notifications, Downloads, Focus, Alarms, AI Dock, Drop, Undo, and Desktops.")
                .multilineTextAlignment(.center).frame(maxWidth: 480)
                .font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 4)
            HStack(spacing: 10) {
                Link("GitHub", destination: URL(string: "https://github.com/DigitalOtakuX/NotchFlow")!)
                Text("·").foregroundStyle(.tertiary)
                Link("Built on Veylit (MIT)", destination: URL(string: "https://github.com/code-savan/veylit")!)
                Text("·").foregroundStyle(.tertiary)
                Link("mediaremote-adapter (BSD-3)", destination: URL(string: "https://github.com/ungive/mediaremote-adapter")!)
                Text("·").foregroundStyle(.tertiary)
                Link("SkyLightWindow (MIT)", destination: URL(string: "https://github.com/Lakr233/SkyLightWindow")!)
            }
            .font(.system(size: 11)).padding(.top, 10)
            Spacer()
            Text("MIT licensed. 100% local, private, and open source — no telemetry, no accounts, and no background cloud calls.")
                .multilineTextAlignment(.center).frame(maxWidth: 500)
                .font(.system(size: 11)).foregroundStyle(.tertiary).padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
