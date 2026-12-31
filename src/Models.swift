// NotchFlow models. Each area of the app owns a small @Observable model, so a
// view re-renders only when a value it actually reads changes.

import AppKit
import SwiftUI
import Observation

// MARK: - Preferences

enum P {
    static let defaults = UserDefaults.standard
    static func bool(_ k: String, _ d: Bool) -> Bool { defaults.object(forKey: k) == nil ? d : defaults.bool(forKey: k) }
    static func double(_ k: String, _ d: Double) -> Double { defaults.object(forKey: k) == nil ? d : defaults.double(forKey: k) }
    static func set(_ v: Any?, _ k: String) { defaults.set(v, forKey: k) }
    static var hoverExpand: Bool { bool("hoverExpand", true) }
    static var hudVolume: Bool { bool("hudVolume", true) }
    static var hudBrightness: Bool { bool("hudBrightness", true) }
    static var hudBattery: Bool { bool("hudBattery", true) }
    static var gestures: Bool { bool("gestures", true) }
    static var showCalendar: Bool { bool("showCalendar", true) }
    static var idleMeeting: Bool { bool("idleMeeting", true) }
    static var trackPeek: Bool { bool("trackPeek", true) }
    static var idleClock: Bool { bool("idleClock", false) }
    static var launchAtLogin: Bool { bool("launchAtLogin", false) }
    static var lockCard: Bool { bool("lockCards", true) }
    static var lockTitles: Bool { bool("lockTitles", true) }
    static var haptics: Bool { bool("haptics", true) }
    static var alwaysVisible: Bool { bool("alwaysVisible", false) }
    static var preferredDisplay: String { defaults.string(forKey: "preferredDisplay") ?? "automatic" }
    static var style: IslandStyle { IslandStyle(rawValue: defaults.string(forKey: "islandStyle") ?? "") ?? .glass }
    static var glassClarity: Double { double("glassClarity", 0.58) }
    static var compactIsland: Bool { bool("compactIsland", true) }
    static var bluetooth: Bool { bool("bluetoothCards", true) }
    static var clipboard: Bool { bool("clipboardHistory", true) }
    static var autoPrivacyShare: Bool { bool("autoPrivacyShare", true) }
    static var autoPrivacyCamera: Bool { bool("autoPrivacyCamera", false) }
    static var autoPrivacyMirror: Bool { bool("autoPrivacyMirror", true) }
    static var iphoneActivities: Bool { bool("iphoneActivities", true) }
    static var ignoreBrowserMedia: Bool { bool("ignoreBrowserMedia", true) }
}

// MARK: - Island

/// How the island is drawn.
enum IslandStyle: String, CaseIterable, Identifiable {
    /// Pure black, flush with the top and flared like the hardware notch.
    case notch
    /// Black at rest; opens into a Liquid Glass card.
    case glass
    /// A floating capsule just below the top edge, glass throughout.
    case floating
    var id: String { rawValue }
    var title: String {
        switch self {
        case .notch: return "Notch"
        case .glass: return "Liquid Glass"
        case .floating: return "Floating"
        }
    }
    var detail: String {
        switch self {
        case .notch: return "Black and flush, like the camera housing."
        case .glass: return "Black at rest, glass when open."
        case .floating: return "A glass capsule that hovers below the edge."
        }
    }
}

enum IslandTab: String, CaseIterable, Identifiable {
    case media, notifications, shelf, focus, today, agents, drop, recent, spaces, clips, convert, devices, help
    var id: String { rawValue }
    /// Pages in swipe order: Page 1 is standalone Now Playing; swipe left for Notifications, Downloads/Shelf, Focus, Today, AI Dock, Drop, Undo, and Desktops.
    static var bar: [IslandTab] {
        allCases.filter {
            switch $0 {
            case .agents: return P.agentsEnabled
            case .spaces: return P.spaces
            case .clips: return P.clipsTab
            case .drop: return P.drop
            case .recent: return P.undo
            case .convert, .devices, .help: return false
            default: return true
            }
        }
    }
    var title: String {
        switch self {
        case .media: return "Now Playing"
        case .today: return "Today"
        case .focus: return "Focus"
        case .notifications: return "Notifications"
        case .agents: return "AI Dock"
        case .spaces: return "Desktops"
        case .shelf: return "Shelf"
        case .clips: return "Copies"
        case .drop: return "Drop"
        case .convert: return "Convert"
        case .recent: return "Undo"
        case .devices: return "Devices"
        case .help: return "Shortcuts"
        }
    }
    var symbol: String {
        switch self {
        case .media: return "play.fill"
        case .today: return "calendar"
        case .focus: return "timer"
        case .notifications: return "bell.badge.fill"
        case .agents: return "terminal.fill"
        case .spaces: return "square.grid.2x2.fill"
        case .shelf: return "tray.full.fill"
        case .clips: return "quote.opening"
        case .drop: return "paperplane.fill"
        case .convert: return "wand.and.stars"
        case .recent: return "arrow.uturn.backward"
        case .devices: return "headphones"
        case .help: return "questionmark"
        }
    }
}

enum IslandMode: Equatable { case compact, peek, expanded }
enum HUDKind: Equatable { case volume, brightness, battery }
enum PeekKind: Equatable { case track, shelf, device, privacy, activity, drop, agentDone }
enum CompactKind: Equatable { case idle, privacy, alarm, hud, agentApproval, converting, drop, deviceConnect, activity, timer, agents, media, meeting, task, shelf }
enum DragZone: Equatable { case shelf, convert, drop }

struct IslandGeometry: Equatable {
    var hasNotch = false
    var notchWidth: CGFloat = 0
    var barHeight: CGFloat = 24
    /// Width of the "body" between the flares: the hardware notch, or a
    /// virtual notch of the same proportions on Macs without one.
    var baseWidth: CGFloat { hasNotch ? notchWidth : 180 }
}

/// Spacing scale (points). Everything in the island sits on this grid.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 20
    static let cardTop: CGFloat = 10    // gap between the tab bar and the card
}

@MainActor @Observable
final class IslandModel {
    static let shared = IslandModel()

    var mode: IslandMode = .compact
    var pinned = false
    var tab: IslandTab = .media
    var hovering = false
    var geometry = IslandGeometry()
    var style: IslandStyle = P.style
    /// The smaller size, for people who find the open island a lot.
    var compact = P.compactIsland
    var hideBrowserPlayback = P.bool("hideBrowserPlayback", false) {
        didSet {
            P.set(hideBrowserPlayback, "hideBrowserPlayback")
            if peek == .track && !showsTrackInIsland { clearPeek() }
        }
    }
    // Independent width control for the resting island, not the expanded card.
    var restingWidthScale = P.double("restingWidthScale", 1.0)
    var restingScale: CGFloat { CGFloat(max(0, min(1, restingWidthScale))) }
    var restingBaseWidth: CGFloat {
        geometry.hasNotch ? geometry.baseWidth : max(PetStage.shared.kind == nil ? 36 : 96, 36 + 144 * restingScale)   // a pet needs room to turn
    }
    func restingWing(for kind: CompactKind) -> CGFloat {
        let natural = wing(for: kind)
        return natural == 0 ? 0 : min(natural, max(28, natural * restingScale))
    }
    var restingPadding: CGFloat { 4 + 4 * restingScale }
    /// Space either side of what's in the open island.
    var cardInset: CGFloat { compact ? 18 : 22 }
    /// DynamicBar compact width (378 pt for Now Playing), adapting automatically when a page needs more room.
    private var expandedWidth: CGFloat {
        guard compact else { return 492 }
        if dropTargeted { return 418 }
        switch tab {
        case .media, .focus: return 378
        case .spaces: return SpacesModel.shared.desktops.count > 6 ? 416 : 378
        case .agents: return 442
        case .drop: return 428
        case .shelf: return (Activities.shared.files.isEmpty && ScreenshotWatcher.shared.activeDownload == nil) ? 378 : 432
        case .convert: return (ConvertModel.shared.staged.isEmpty && ConvertModel.shared.outputs.isEmpty && !ConvertModel.shared.busy) ? 378 : 418
        case .today, .notifications, .recent, .clips, .devices, .help: return 422
        }
    }
    var glassClarity = P.glassClarity
    var hud: HUDKind?
    var hudValue: Double = 0
    var hudCharging = false
    var peek: PeekKind?
    var dropTargeted = false
    var dragZone: DragZone = .drop
    var nudge: CGFloat = 0           // horizontal swipe feedback
    var tabForward = true
    @ObservationIgnored var userChoseTab = false
    /// Tracks the latest completed/notified event (download, screenshot, AI work done, conversion, etc.)
    /// so hovering the notch opens straight to it without swiping, even after the brief peek fades.
    @ObservationIgnored var recentAttention: (tab: IslandTab, expires: Date)?

    @ObservationIgnored private var hudWork: DispatchWorkItem?
    @ObservationIgnored private var peekWork: DispatchWorkItem?

    var flare: CGFloat { style == .floating ? 0 : 7 }

    private var showsTrackInIsland: Bool { !hideBrowserPlayback || !MediaModel.shared.isBrowser }

    /// What the island is actually showing. Notices, devices and new songs
    /// "peek" out of the compact island without being asked.
    var displayMode: IslandMode {
        if mode == .expanded { return .expanded }
        if peek == .privacy { return .peek }
        if Activities.shared.privacy { return .compact }
        if let peek, peek != .track || showsTrackInIsland { return .peek }
        if LiveCenter.shared.visible != nil { return .peek }
        return .compact
    }

    var compactKind: CompactKind {
        let a = Activities.shared
        if a.privacy { return .privacy }
        if LiveCenter.shared.alarmRinging { return .alarm }
        if hud != nil { return .hud }
        if DevicesModel.shared.connectingDevice != nil { return .deviceConnect }
        if !AgentMonitor.shared.pendingApprovals.isEmpty { return .agentApproval }
        if ConvertModel.shared.busy { return .converting }
        if DropModel.shared.activeTransfer != nil || DropModel.shared.link != nil { return .drop }
        if LiveCenter.shared.activities.first != nil { return .activity }
        if a.hasTimer { return .timer }
        if showsTrackInIsland && MediaModel.shared.active && MediaModel.shared.playing { return .media }
        if P.idleMeeting && CalendarModel.shared.minutesAway != nil { return .meeting }
        if a.taskPinned && !a.task.isEmpty { return .task }
        return .idle
    }

    func wing(for kind: CompactKind) -> CGFloat {
        switch kind {
        case .idle: return PetStage.shared.needsWings ? PetStage.wing : 0
        case .privacy: return geometry.hasNotch ? 22 : 0
        case .media, .shelf: return 28
        case .meeting: return 40
        case .alarm: return 34
        case .hud: return 44
        case .deviceConnect: return 46
        case .agentApproval: return 50
        case .converting: return 42
        case .agents: return 44
        case .timer, .drop: return 44
        case .activity: return 48
        case .task: return geometry.hasNotch ? 92 : 30
        }
    }

    var expandedContentHeight: CGFloat {
        if dropTargeted { return 96 }
        if Activities.shared.privacy && [.today, .notifications, .recent, .spaces, .clips].contains(tab) { return 92 }
        switch tab {
        case .media: return compact ? 110 : 132 + (SecondPlayer.shared.shown == nil ? 0 : 44)
        case .today: return compact ? min(TodayLayout.height, 134) : TodayLayout.height
        case .focus: return Activities.shared.hasTimer ? (compact ? 110 : 114) : (compact ? 110 : 110)
        case .notifications: return NotificationsCard.height
        case .agents: return AgentMonitor.shared.cardHeight
        case .spaces: return SpacesModel.shared.cardHeight
        case .shelf: return (Activities.shared.files.isEmpty && ScreenshotWatcher.shared.activeDownload == nil) ? 114 : (ScreenshotWatcher.shared.activeDownload != nil ? 164 : 140)
        case .drop: return DropModel.shared.cardHeight
        case .convert: return ConvertModel.shared.cardHeight
        case .recent: return RecentCard.height
        case .clips: return ClipsCard.height
        case .devices: return DevicesModel.shared.cardHeight
        case .help: return Help.height
        }
    }

    /// Distance from the top of the screen to the top of the island.
    var topInset: CGFloat {
        guard style == .floating else { return 0 }
        return displayMode == .compact ? 3 : geometry.barHeight + 6
    }

    var headerInBar: Bool { true }

    /// Exact hardware-notch safe top clearance (pure dark space — no header clutter).
    var expandedTop: CGFloat {
        style == .floating ? 16 : max(geometry.barHeight, 34)
    }

    /// Subtle DynamicBar-style page dots row at the bottom.
    var expandedFooter: CGFloat { 20 }

    /// How tall the closed island is when no pet is walking under it.
    var restHeight: CGFloat { style == .floating ? geometry.barHeight - 6 : geometry.barHeight }

    /// The part that answers the pointer. A walking pet never gets in the way of what's below it.
    var touchSize: CGSize {
        let size = targetSize
        return displayMode == .compact ? CGSize(width: size.width, height: restHeight) : size
    }

    var targetSize: CGSize {
        let g = geometry, f = flare
        switch displayMode {
        case .compact:
            let w = restingBaseWidth + restingWing(for: compactKind) * 2
            return CGSize(width: w + f * 2, height: restHeight + PetStage.shared.floor)
        case .peek:
            let top = style == .floating ? 0 : g.barHeight
            let isNotice = LiveCenter.shared.visible != nil && peek != .privacy
            let w: CGFloat = isNotice
                ? max(g.baseWidth + 158, 368)
                : (compact ? max(g.baseWidth + 108, 312) : max(g.baseWidth + 148, 356))
            let h: CGFloat = isNotice ? 64 : 52
            return CGSize(width: w + f * 2, height: top + h)
        case .expanded:
            let top = expandedTop
            let padTop: CGFloat = 4
            let padBottom: CGFloat = 4
            return CGSize(
                width: expandedWidth + f * 2,
                height: top + padTop + expandedContentHeight + expandedFooter + (Tips.shared.current == nil ? 0 : Tips.height) + padBottom
            )
        }
    }

    var cornerRadius: CGFloat {
        switch displayMode {
        case .compact: return style == .floating ? (geometry.barHeight - 6) / 2 : min(12, geometry.barHeight / 2)
        case .peek: return style == .floating ? 22 : 22
        case .expanded: return compact ? 24 : 28
        }
    }

    /// The tab that best matches what's happening right now.
    var relevantTab: IslandTab {
        if !AgentMonitor.shared.pendingApprovals.isEmpty { return .agents }
        if ConvertModel.shared.busy { return .convert }
        if LiveCenter.shared.alarmRinging || !LiveCenter.shared.activities.isEmpty { return .today }
        if let start = CalendarModel.shared.start, start.timeIntervalSinceNow < 600, (CalendarModel.shared.end ?? start) > Date() { return .today }
        if Activities.shared.hasTimer && !MediaModel.shared.playing { return .focus }
        if MediaModel.shared.playing { return .media }
        if Activities.shared.hasTimer { return .focus }
        return tab == .devices || tab == .help || tab == .convert ? .media : tab
    }

    // MARK: transient states

    func noteAttention(_ tab: IslandTab, seconds: Double = 120) {
        recentAttention = (tab, Date().addingTimeInterval(seconds))
    }

    func clearAttention() {
        recentAttention = nil
    }

    /// Decides which card should open automatically when the user moves the pointer to the notch:
    /// always matches whatever is currently visible on the notch, OR whatever just finished (unread).
    func hoverTargetTab(consume: Bool = true) -> IslandTab {
        let now = Date()

        // 1. If a peek or live banner is visibly showing on the notch right now, open directly to it.
        if let currentPeek = peek {
            if consume { recentAttention = nil }
            switch currentPeek {
            case .agentDone: return .agents
            case .shelf: return .shelf
            case .drop: return .drop
            case .device: return .devices
            case .track: return .media
            case .activity: return .today
            case .privacy: return .media
            }
        }
        if LiveCenter.shared.visible != nil {
            if let attn = recentAttention, attn.expires > now, attn.tab == .convert || attn.tab == .focus || attn.tab == .agents {
                if consume { recentAttention = nil }
                return attn.tab
            }
            if consume { recentAttention = nil }
            return LiveCenter.shared.visible?.kind == "alarm" ? .today : .notifications
        }

        // 2. Urgent / active sessions currently claiming the notch.
        if !AgentMonitor.shared.pendingApprovals.isEmpty { return .agents }
        if ConvertModel.shared.busy { return .convert }
        if DropModel.shared.activeTransfer != nil || DropModel.shared.link != nil { return .drop }
        if LiveCenter.shared.alarmRinging { return .today }
        if Activities.shared.completed { return .focus }

        // 3. Unread recent completion (AI work done, download finished, screenshot taken, file converted, device connected).
        if let attn = recentAttention, attn.expires > now {
            if consume { recentAttention = nil }
            return attn.tab
        }
        if consume { recentAttention = nil }

        // 4. Otherwise match whatever is visibly showing on the closed compact notch right now.
        switch compactKind {
        case .deviceConnect: return .devices
        case .media: return .media
        case .timer: return .focus
        case .activity, .meeting, .alarm: return .today
        case .drop: return .drop
        case .converting: return .convert
        case .agentApproval: return .agents
        default:
            if ScreenshotWatcher.shared.activeDownload != nil { return .shelf }
            return .media
        }
    }

    func showHUD(_ kind: HUDKind, value: Double, charging: Bool = false, seconds: Double = 1.6) {
        guard mode != .expanded, !Activities.shared.privacy else { return }
        let animate = hud != kind
        if animate { withAnimation(Motion.pick(Motion.morph)) { hud = kind } }
        hudValue = value; hudCharging = charging
        IslandController.shared?.revealForAlert()
        hudWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(Motion.pick(Motion.shrink)) { IslandModel.shared.hud = nil }
            IslandController.shared?.syncFullscreenVisibility()
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func showPeek(_ kind: PeekKind, seconds: Double = 3.2) {
        if kind != .privacy && Activities.shared.privacy { return }
        if kind == .track && !showsTrackInIsland { return }
        switch kind {
        case .agentDone: noteAttention(.agents, seconds: 120)
        case .shelf: noteAttention(.shelf, seconds: 120)
        case .drop: noteAttention(.drop, seconds: 90)
        case .device: noteAttention(.devices, seconds: 45)
        case .activity: noteAttention(.today, seconds: 60)
        case .track: clearAttention()
        case .privacy: break
        }
        guard mode != .expanded, !hovering else { return }
        withAnimation(Motion.pick(Motion.grow)) { peek = kind }
        IslandController.shared?.revealForAlert()
        peekWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(Motion.pick(Motion.shrink)) { IslandModel.shared.peek = nil }
            IslandController.shared?.syncFullscreenVisibility()
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func clearPeek() { peekWork?.cancel(); peek = nil }

    func select(_ newTab: IslandTab) {
        guard newTab != tab else { return }
        let order = IslandTab.bar
        let oldIdx = order.firstIndex(of: tab) ?? IslandTab.allCases.firstIndex(of: tab) ?? 0
        let newIdx = order.firstIndex(of: newTab) ?? IslandTab.allCases.firstIndex(of: newTab) ?? 0
        tabForward = newIdx > oldIdx
        userChoseTab = true
        withAnimation(Motion.pick(Motion.morph)) { tab = newTab }
    }

    /// Two-finger swipe left/right steps cleanly through pages just like DynamicBar.
    func stepTab(forward: Bool) -> Bool {
        let pages = IslandTab.bar
        guard !pages.isEmpty else { return false }
        let current = pages.firstIndex(of: tab) ?? 0
        let next = current + (forward ? 1 : -1)
        guard pages.indices.contains(next) else { return false }
        select(pages[next])
        return true
    }

    func setStyle(_ newStyle: IslandStyle) {
        P.set(newStyle.rawValue, "islandStyle")
        withAnimation(Motion.pick(Motion.morph)) { style = newStyle }
    }
}

// MARK: - Media

@MainActor @Observable
final class MediaModel {
    static let shared = MediaModel()

    var active = false
    var playing = false
    var title = ""
    var artist = ""
    var album = ""
    var bundleID = ""
    var appName = "Media"
    var appIcon: NSImage?
    var artwork: NSImage?
    /// Browsers often send their own logo when a page has no picture.
    var artworkIsIcon = false
    var accent = Color.white
    var accentNS = NSColor.white
    var duration: Double = 0
    var elapsedBase: Double = 0
    var stamp = Date()
    var rate: Double = 0
    var canSkip = true
    var supportsSkip15 = false
    var error: String?
    var trackKey = ""

    // Match the Now Playing source, even when a different app is in front.
    // Browser variants and their helpers often append a dotted suffix.
    nonisolated private static let browserIDs = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.apple.webkit",
        "com.google.chrome", "org.chromium.chromium",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.brave.browser", "com.microsoft.edgemac",
        "company.thebrowser.browser", "company.thebrowser.dia",
        "app.zen-browser.zen", "com.vivaldi.vivaldi",
        "com.operasoftware.opera", "com.operasoftware.operagx",
        "com.kagi.kagimacos", "com.duckduckgo.macos.browser",
        "ai.perplexity.comet", "com.sigmaos.sigmaos",
        "one.ablaze.floorp", "net.waterfox.waterfox", "org.torproject.torbrowser"
    ]

    nonisolated static func isBrowserBundle(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        guard !id.isEmpty else { return false }
        if browserIDs.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return true }
        if id.contains(".webkit.") || id.contains("browser") { return true }
        return false
    }

    var isBrowser: Bool { Self.isBrowserBundle(bundleID) }

    func elapsed(at date: Date = Date()) -> Double {
        let delta = rate > 0 ? date.timeIntervalSince(stamp) * rate : 0
        let value = elapsedBase + delta
        return max(0, duration > 0 ? min(value, duration) : value)
    }

    func scrub(to seconds: Double) {
        elapsedBase = seconds; stamp = Date()
        MediaEngine.shared.seek(to: seconds)
    }

    func openApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    var displayTitle: String { title.isEmpty ? "Now Playing" : title }
    var displayArtist: String { artist.isEmpty ? appName : artist }
}

// MARK: - System

@MainActor @Observable
final class SystemModel {
    static let shared = SystemModel()
    var volume: Float = 0.5
    var muted = false
    var volumeSupported = true
    var muteSupported = false
    var deviceName = ""
    var deviceID: UInt32 = 0
    var outputs: [AudioOutput] = []
    var audioError: String?
    var brightness: Float = 0.8
    var hasBattery = false
    var batteryLevel = 100
    var charging = false
    var plugged = false

    var batterySymbol: String {
        if plugged && charging { return "battery.100percent.bolt" }
        switch batteryLevel {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

// MARK: - Calendar

@MainActor @Observable
final class CalendarModel {
    static let shared = CalendarModel()
    var title: String?
    var start: Date?
    var end: Date?
    var id: String?
    var location: String?
    var joinURL: URL?
    var color = Color.accentColor
    var calendarName = ""
    var connected = false
    var denied = false
    var status = "Connect Calendar to see what's next."
    /// Minutes until the next meeting, once it's within half an hour. 0 means it's starting.
    private(set) var minutesAway: Int?

    static func minutesAway(_ start: Date?, now: Date = Date()) -> Int? {
        guard let s = start?.timeIntervalSince(now), s > -120, s <= 1800 else { return nil }
        return max(0, Int((s / 60).rounded(.up)))
    }
    func tick() {
        let m = Self.minutesAway(start)
        if m != minutesAway { withAnimation(Motion.pick(Motion.morph)) { minutesAway = m } }
    }
}
