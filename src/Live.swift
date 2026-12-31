// Notifications & Alerts:
//   • Intercepts incoming macOS Notification Center banners via AXObserver + fast Accessibility scan
//     and dismisses the right-side macOS banner immediately (when enabled) so notifications live in
//     the notch instead of the right edge.
//   • Displays each new notification in a sleek 5-second macOS Liquid Glass notch banner with a
//     close (×) button and pause-on-hover.
//   • Closing before 5s dismisses it cleanly; letting the 5s timeout finish stores it inside the
//     dedicated Notifications tab (right after Ask AI) where you can open, clear, or Clear All.

import AppKit
import SwiftUI
import UserNotifications
import ApplicationServices
import Observation

extension P {
    static var mirrorBanners: Bool { bool("mirrorBanners", true) }
    static var dismissMacBanners: Bool { bool("dismissMacBanners", true) }
}

struct LiveNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let detail: String
    let kind: String
    let app: String
    var read: Bool = false
    let date = Date()

    init(title: String, detail: String, kind: String, app: String = "", read: Bool = false) {
        self.title = title
        self.detail = detail
        self.kind = kind
        self.app = app
        self.read = read
    }

    var symbol: String {
        switch kind {
        case "alarm": return "alarm.fill"
        case "focus": return "checkmark.circle.fill"
        case "calendar": return "calendar"
        case "battery": return "battery.25percent"
        case "notification": return "bell.badge.fill"
        case "clipboard": return "doc.on.clipboard.fill"
        case "undo": return "clock.arrow.circlepath"
        default: return "bell.fill"
        }
    }

    @MainActor var tint: Color {
        switch kind {
        case "alarm": return Ink.alarm
        case "focus": return Ink.focus
        case "battery": return .red
        case "calendar": return CalendarModel.shared.color
        case "notification": return Color(red: 0.45, green: 0.76, blue: 1.0)
        default: return .white
        }
    }
}

/// Resolves genuine macOS app icons by localized display name (running apps, /Applications, /System/Applications).
@MainActor
enum NotificationAppIcons {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    static func icon(for appName: String) -> NSImage? {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = trimmed.lowercased() as NSString
        if let hit = cache.object(forKey: key) { return hit }

        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
        }), let img = running.icon {
            cache.setObject(img, forKey: key)
            return img
        }

        let roots = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            NSHomeDirectory() + "/Applications",
        ]
        let fm = FileManager.default
        for root in roots {
            let direct = "\(root)/\(trimmed).app"
            if fm.fileExists(atPath: direct) {
                let img = NSWorkspace.shared.icon(forFile: direct)
                cache.setObject(img, forKey: key)
                return img
            }
        }
        return nil
    }

    static func activateApp(named appName: String) -> Bool {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            running.activate(options: [])
            return true
        }
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        let fm = FileManager.default
        for root in roots {
            let direct = "\(root)/\(trimmed).app"
            if fm.fileExists(atPath: direct) {
                NSWorkspace.shared.open(URL(fileURLWithPath: direct))
                return true
            }
        }
        return false
    }
}

@MainActor @Observable
final class LiveCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LiveCenter()

    /// Stored notifications shown in the Notifications tab (newest first).
    var notices: [LiveNotice] = []
    /// Notification currently peeking out of the notch for 5 seconds.
    var visible: LiveNotice?
    /// Countdown metadata for the smooth 5-second progress hairline on the notch notification banner.
    var visibleStartedAt: Date = Date()
    var visibleDuration: TimeInterval = 5.0
    var visibleRemaining: TimeInterval = 5.0
    var visiblePaused: Bool = false

    func remainingFraction(at now: Date) -> Double {
        let total = max(0.5, visibleDuration)
        let left = visiblePaused ? visibleRemaining : max(0, visibleRemaining - now.timeIntervalSince(visibleStartedAt))
        return max(0, min(1, left / total))
    }

    var alarmDate: Date? = {
        let value = UserDefaults.standard.double(forKey: "alarmDate")
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }()
    var alarmRinging = false
    var permission = "Notifications are off until you turn them on."
    var bridgeStatus = "Captures macOS banners into the notch. Needs Accessibility permission."
    var bannerApps = P.defaults.stringArray(forKey: "bannerApps") ?? []
    var mutedApps = Set(P.defaults.stringArray(forKey: "mutedBannerApps") ?? [])
    var activities: [LiveActivity] = []

    var unreadCount: Int { notices.filter { !$0.read }.count }

    func mute(_ app: String, _ on: Bool) {
        if on { mutedApps.insert(app) } else { mutedApps.remove(app) }
        P.set(mutedApps.sorted(), "mutedBannerApps")
    }

    @ObservationIgnored private var visibleWork: DispatchWorkItem?
    @ObservationIgnored private var lastEventID: String?
    @ObservationIgnored private var lastBatteryLow = false
    @ObservationIgnored private var lastSound = Date.distantPast
    @ObservationIgnored private var bannerTimer: Timer?
    @ObservationIgnored private let bannerQueue = DispatchQueue(label: "notchflow.banners", qos: .userInitiated)
    @ObservationIgnored private var bannerBusy = false
    @ObservationIgnored private var bannerMemory = BannerMemory()
    @ObservationIgnored private var lastExternalNotice = Date.distantPast
    @ObservationIgnored private var lastPermissionRefresh = Date.distantPast
    @ObservationIgnored private var axObserver: AXObserver?
    @ObservationIgnored private var observedNCPID: pid_t = 0

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == "app.notchflow.mac" ? UNUserNotificationCenter.current() : nil
    }

    func start() {
        center?.delegate = self
        refreshPermission()
        LockCards.shared.start()
        attachBannerObserverIfNeeded()
        // Fast lightweight fallback poll (0.5s) in case Notification Center restarts or skips a window event.
        let t = Timer(timeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in
                LiveCenter.shared.attachBannerObserverIfNeeded()
                LiveCenter.shared.scanBanners()
            }
        }
        t.tolerance = 0.15
        RunLoop.main.add(t, forMode: .common)
        bannerTimer = t
        if let date = alarmDate, date > Date() { scheduleAlarmNotification(date) }
        IPhoneActivityBridge.shared.start()
    }

    // MARK: live activities

    func upsertActivity(_ activity: LiveActivity, announce: Bool = true) {
        if let i = activities.firstIndex(where: { $0.id == activity.id }) {
            if activities[i] != activity { activities[i] = activity }
        } else {
            withAnimation(Motion.pick(Motion.morph)) { activities.insert(activity, at: 0) }
            if announce { IslandModel.shared.showPeek(.activity, seconds: 3.6) }
        }
    }

    func endActivity(_ id: String) {
        guard activities.contains(where: { $0.id == id }) else { return }
        withAnimation(Motion.pick(Motion.morph)) { activities.removeAll { $0.id == id } }
    }

    func receiveActivity(_ url: URL) {
        guard P.bool("allowLocalAlerts", false),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        let id = q("id") ?? q("app") ?? "shortcut"
        if q("end") == "1" { endActivity(id); return }
        guard let title = q("title"), !title.isEmpty else { return }
        upsertActivity(LiveActivity(id: id, app: q("app") ?? "Shortcuts", symbol: q("symbol") ?? "bolt.fill", title: String(title.prefix(80)),
                                    detail: String((q("detail") ?? "").prefix(60)), progress: q("progress").flatMap(Double.init).map { max(0, min(1, $0)) },
                                    source: .shortcut))
    }

    private func expireActivities() {
        let stale = activities.filter { $0.source == .shortcut && Date().timeIntervalSince($0.updated) > 7200 }
        for a in stale { endActivity(a.id) }
    }

    func refreshPermission() {
        center?.getNotificationSettings { settings in
            let text = settings.authorizationStatus == .authorized ? "Notifications are on. Lock-screen delivery follows System Settings." : "Notifications are off. Turn them on here or in System Settings."
            Task { @MainActor in if LiveCenter.shared.permission != text { LiveCenter.shared.permission = text } }
        }
    }

    func enableNotifications() {
        center?.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                P.set(granted, "liveNotifications"); LiveCenter.shared.refreshPermission()
                if granted, let date = LiveCenter.shared.alarmDate { LiveCenter.shared.scheduleAlarmNotification(date) }
            }
        }
    }

    // MARK: - 5-Second Notch Notification Banner & Stored Tray

    func post(title: String, detail: String, kind: String, app: String = "", notify: Bool = true) {
        let item = LiveNotice(
            title: String(title.prefix(100)),
            detail: String(detail.prefix(240)),
            kind: kind,
            app: app
        )
        withAnimation(Motion.pick(Motion.snappy)) {
            notices.insert(item, at: 0)
            if notices.count > 12 { notices.removeLast(notices.count - 12) }
        }
        if !Activities.shared.privacy && IslandModel.shared.mode != .expanded {
            let duration: TimeInterval = (kind == "alarm") ? 12.0 : 5.0
            IslandModel.shared.clearPeek()
            visibleStartedAt = Date()
            visibleDuration = duration
            visibleRemaining = duration
            visiblePaused = false
            withAnimation(Motion.pick(Motion.grow)) { visible = item }
            IslandController.shared?.revealForAlert()
            haptic(.alignment)
            scheduleVisibleTimeout(after: duration)
        } else if IslandModel.shared.mode == .expanded && IslandModel.shared.tab == .notifications {
            markAllRead()
        }
        if notify && P.bool("liveNotifications", false) && !Activities.shared.privacy {
            let content = UNMutableNotificationContent(); content.title = "NotchFlow"; content.body = title
            center?.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    private func scheduleVisibleTimeout(after seconds: TimeInterval) {
        visibleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.timeoutVisible()
        }
        visibleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, seconds), execute: work)
    }

    /// Called automatically when the 5-second timeout expires: folds the banner into the notch
    /// and leaves the notification stored in the Notifications tab (with context-aware hover ready).
    func timeoutVisible() {
        visibleWork?.cancel()
        visibleWork = nil
        visiblePaused = false
        guard let current = visible else { return }
        withAnimation(Motion.pick(Motion.shrink)) { visible = nil }
        IslandController.shared?.syncFullscreenVisibility()
        // Don't override a more specific attention target like Convert/Focus; otherwise point hover to Notifications.
        if current.kind != "alarm" && IslandModel.shared.recentAttention?.tab != .convert && IslandModel.shared.recentAttention?.tab != .focus {
            IslandModel.shared.noteAttention(.notifications, seconds: 120)
        }
    }

    /// Pauses the 5-second timer while the pointer rests on the notification banner so you can read or click Close.
    func setPeekHover(_ hovering: Bool) {
        guard visible != nil else { return }
        if hovering && !visiblePaused {
            visiblePaused = true
            visibleWork?.cancel()
            visibleWork = nil
            let elapsed = Date().timeIntervalSince(visibleStartedAt)
            visibleRemaining = max(0.8, visibleRemaining - elapsed)
        } else if !hovering && visiblePaused {
            visiblePaused = false
            visibleStartedAt = Date()
            scheduleVisibleTimeout(after: visibleRemaining)
        }
    }

    /// User clicked the Close (×) button before the 5-second timeout: dismisses & removes cleanly.
    func closeVisible() {
        visibleWork?.cancel()
        visibleWork = nil
        visiblePaused = false
        if let current = visible {
            withAnimation(Motion.pick(Motion.snappy)) {
                notices.removeAll { $0.id == current.id }
            }
        }
        withAnimation(Motion.pick(Motion.shrink)) { visible = nil }
        IslandController.shared?.syncFullscreenVisibility()
        if IslandModel.shared.recentAttention?.tab == .notifications {
            IslandModel.shared.clearAttention()
        }
        IslandController.shared?.suppressHover(0.65)
        haptic()
    }

    /// User clicked the notification banner body: opens source app (if any) or expands straight to Notifications.
    func openVisible() {
        guard let current = visible else { return }
        visibleWork?.cancel()
        visibleWork = nil
        visiblePaused = false
        markRead(current.id)
        withAnimation(Motion.pick(Motion.shrink)) { visible = nil }
        if !current.app.isEmpty, NotificationAppIcons.activateApp(named: current.app) {
            IslandController.shared?.suppressHover(0.65)
            haptic()
        } else {
            IslandController.shared?.open(.notifications, pinned: false)
        }
    }

    func dismissVisible() {
        visibleWork?.cancel()
        visibleWork = nil
        visiblePaused = false
        withAnimation(Motion.pick(Motion.shrink)) { visible = nil }
        IslandController.shared?.syncFullscreenVisibility()
    }

    func removeNotice(_ id: UUID) {
        withAnimation(Motion.pick(Motion.snappy)) {
            notices.removeAll { $0.id == id }
        }
        if notices.isEmpty && IslandModel.shared.recentAttention?.tab == .notifications {
            IslandModel.shared.clearAttention()
        }
    }

    func clearNotices() {
        withAnimation(Motion.pick(Motion.snappy)) {
            notices.removeAll()
        }
        if IslandModel.shared.recentAttention?.tab == .notifications {
            IslandModel.shared.clearAttention()
        }
    }

    func markRead(_ id: UUID) {
        if let idx = notices.firstIndex(where: { $0.id == id }) {
            notices[idx].read = true
        }
    }

    func markAllRead() {
        for idx in notices.indices where !notices[idx].read {
            notices[idx].read = true
        }
    }

    func openNotice(_ notice: LiveNotice) {
        markRead(notice.id)
        if !notice.app.isEmpty {
            _ = NotificationAppIcons.activateApp(named: notice.app)
            IslandController.shared?.collapse()
            haptic()
        }
    }

    // MARK: - Alarm, Calendar, Battery & Shortcuts

    static func nextAlarm(time: Date, now: Date = Date()) -> Date {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        return Calendar.current.nextDate(after: now, matching: parts, matchingPolicy: .nextTime) ?? now.addingTimeInterval(86400)
    }

    func setAlarm(_ date: Date) {
        alarmDate = date; alarmRinging = false
        P.set(date.timeIntervalSince1970, "alarmDate")
        scheduleAlarmNotification(date)
    }

    private func scheduleAlarmNotification(_ date: Date) {
        center?.removePendingNotificationRequests(withIdentifiers: ["notchflow.alarm"])
        guard P.bool("liveNotifications", false), date > Date() else { return }
        let content = UNMutableNotificationContent(); content.title = "NotchFlow alarm"; content.body = "Time's up."; content.sound = .default
        center?.add(UNNotificationRequest(identifier: "notchflow.alarm", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)))
    }

    func stopAlarm() {
        alarmDate = nil; alarmRinging = false; P.set(nil, "alarmDate")
        center?.removePendingNotificationRequests(withIdentifiers: ["notchflow.alarm"])
        center?.removeDeliveredNotifications(withIdentifiers: ["notchflow.alarm"])
        if visible?.kind == "alarm" { dismissVisible() }
    }

    func snooze() { stopAlarm(); setAlarm(Date().addingTimeInterval(300)) }

    func tick() {
        let now = Date()
        CalendarModel.shared.tick()
        if let date = alarmDate, date <= now {
            alarmDate = nil; P.set(nil, "alarmDate"); alarmRinging = true; lastSound = now
            post(title: "Alarm", detail: "Snooze for five minutes or stop it.", kind: "alarm", notify: false)
            if !Activities.shared.privacy { NSSound(named: "Glass")?.play() }
        }
        if alarmRinging && now.timeIntervalSince(lastSound) >= 10 && now.timeIntervalSince(notices.first(where: { $0.kind == "alarm" })?.date ?? now) < 120 {
            lastSound = now
            if !Activities.shared.privacy { NSSound(named: "Glass")?.play() }
        }
        let cal = CalendarModel.shared
        if let date = cal.start, let id = cal.id, date.timeIntervalSince(now) <= 300, (cal.end ?? date) > now, lastEventID != id {
            lastEventID = id
            post(title: cal.title ?? "Calendar event", detail: date > now ? "Starts in \(max(1, Int(ceil(date.timeIntervalSince(now) / 60)))) min" : "Happening now", kind: "calendar", app: "Calendar")
        }
        let sys = SystemModel.shared
        let low = sys.hasBattery && sys.batteryLevel <= 20 && !sys.plugged
        if low && !lastBatteryLow { LivingLight.shared.moment(warm: true); post(title: "Battery at \(sys.batteryLevel)%", detail: "Connect power when it suits you.", kind: "battery") }
        lastBatteryLow = low
        if now.timeIntervalSince(lastPermissionRefresh) > 60 { lastPermissionRefresh = now; refreshPermission(); expireActivities() }
    }

    func receive(_ url: URL) {
        guard P.bool("allowLocalAlerts", false), Date().timeIntervalSince(lastExternalNotice) >= 2,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let title = components.queryItems?.first(where: { $0.name == "title" })?.value, !title.isEmpty else { return }
        lastExternalNotice = Date()
        post(title: title, detail: components.queryItems?.first(where: { $0.name == "body" })?.value ?? "From a Shortcut", kind: "automation", app: "Shortcuts", notify: false)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        Task { @MainActor in IslandController.shared?.open(.notifications); completionHandler() }
    }

    func requestBannerAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    // MARK: - Reactive AXObserver + Banner Interception

    private func attachBannerObserverIfNeeded() {
        guard P.mirrorBanners, AXIsProcessTrusted() else {
            detachBannerObserver()
            return
        }
        guard let nc = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else {
            detachBannerObserver()
            return
        }
        let pid = nc.processIdentifier
        if observedNCPID == pid && axObserver != nil { return }
        detachBannerObserver()

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, _ in
            Task { @MainActor in LiveCenter.shared.scanBanners() }
        }
        guard AXObserverCreate(pid, callback, &obs) == .success, let observer = obs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        AXObserverAddNotification(observer, appEl, kAXWindowCreatedNotification as CFString, nil)
        AXObserverAddNotification(observer, appEl, kAXLayoutChangedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        axObserver = observer
        observedNCPID = pid
    }

    private func detachBannerObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        axObserver = nil
        observedNCPID = 0
    }

    private func scanBanners() {
        guard P.mirrorBanners, !Activities.shared.privacy, !LockCards.isLocked, !bannerBusy else { return }
        guard AXIsProcessTrusted() else {
            let s = "Accessibility permission is needed. Use Grant Access below."
            if bridgeStatus != s { bridgeStatus = s }
            return
        }
        let status = P.dismissMacBanners
            ? "Moving macOS banners into the notch automatically (5s preview, then stored in Notifications)."
            : "Mirroring visible macOS banners into the notch."
        if bridgeStatus != status { bridgeStatus = status }
        guard let process = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else { return }
        bannerBusy = true
        let pid = process.processIdentifier
        let autoDismiss = P.dismissMacBanners
        let muted = mutedApps
        bannerQueue.async {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.12)
            let windows = AXNode(application).kids(kAXWindowsAttribute)
            let captured = windows.prefix(6).flatMap { Banner.allCaptured(in: $0) }
            let banners = captured.map(\.banner)
            // Only auto-dismiss when a small toast (1–3 banners) appears, never when the full Notification Center drawer is open.
            let shouldDismissRightSide = autoDismiss && !captured.isEmpty && captured.count <= 3
            if shouldDismissRightSide {
                for item in captured where item.banner.app != "NotchFlow" && !muted.contains(item.banner.app) {
                    item.node.dismissBanner()
                }
            }
            Task { @MainActor in
                let live = LiveCenter.shared
                live.bannerBusy = false
                guard P.mirrorBanners, !Activities.shared.privacy, !LockCards.isLocked else { return }
                for b in live.bannerMemory.fresh(banners) where b.app != "NotchFlow" {
                    if !b.app.isEmpty, !live.bannerApps.contains(b.app) {
                        live.bannerApps = (live.bannerApps + [b.app]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                        P.set(live.bannerApps, "bannerApps")
                    }
                    guard !live.mutedApps.contains(b.app) else { continue }
                    let headline = b.lines.first ?? b.app
                    let body = b.lines.dropFirst().joined(separator: " · ")
                    live.post(title: headline, detail: body, kind: "notification", app: b.app, notify: false)
                }
            }
        }
    }
}
