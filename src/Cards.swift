// The expanded cards. Each reads only the model it needs.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func clock(_ seconds: Double) -> String {
    let n = Int(max(0, seconds.isFinite ? seconds : 0))
    return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
}

/// A soft rounded "well" that groups related content inside a card.
struct Well<Content: View>: View {
    var padding: CGFloat = Space.m
    var vertical: CGFloat = 10
    @ViewBuilder var content: () -> Content
    @State private var hover = false
    var body: some View {
        content()
            .padding(.horizontal, padding).padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(hover ? Ink.fillHover.opacity(0.75) : Ink.well))
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.15), value: hover)
    }
}

// MARK: - Now Playing

struct MediaCard: View {
    var ns: Namespace.ID
    var body: some View {
        let media = MediaModel.shared, compact = IslandModel.shared.compact
        if !media.active {
            VStack(spacing: 6) {
                Image(systemName: "music.note")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Ink.tertiary)
                Text(media.error ?? "Nothing Playing")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                if media.error != nil {
                    Button("Reconnect") { MediaEngine.shared.retry() }.buttonStyle(ChipButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: compact ? 6 : 11) {
                // Artwork glides down and enlarges smoothly from the notch; visualizer glides down beside it.
                HStack(alignment: .center, spacing: compact ? 12 : 14) {
                    Button { media.openApp() } label: {
                        ArtworkView(image: media.artwork, appIcon: media.appIcon, size: compact ? 48 : 58, radius: compact ? 11 : 13, badge: !media.artworkIsIcon, glow: !media.artworkIsIcon)
                    }
                    .buttonStyle(HoverLiftStyle())
                    .matchedGeometryEffect(id: "mediaArt", in: ns)
                    .help("Open \(media.appName)")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.displayTitle)
                            .font(.system(size: 14.5, weight: .semibold)).tracking(-0.2)
                            .lineLimit(1).truncationMode(.tail)
                        HStack(spacing: 5) {
                            Text(media.displayArtist).lineLimit(1).truncationMode(.tail)
                            if !compact && !media.album.isEmpty && media.album != media.title {
                                Text("·").foregroundStyle(Ink.quaternary)
                                Text(media.album).lineLimit(1).truncationMode(.tail).foregroundStyle(Ink.tertiary).layoutPriority(-1)
                            }
                        }
                        .font(.system(size: 12.5)).foregroundStyle(Ink.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .offset(y: 4)))
                    MediaVisualizer(width: 22, height: 15, bars: 5)
                        .opacity(media.playing ? 1 : 0.4)
                        .matchedGeometryEffect(id: "mediaWave", in: ns)
                }
                ScrubberRow()
                    .transition(.opacity.combined(with: .offset(y: 6)))
                ControlsRow()
                    .transition(.opacity.combined(with: .offset(y: 8)))
                if !compact, let other = SecondPlayer.shared.shown {
                    SecondPlayerRow(track: other).transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
        }
    }
}

/// Lifts slightly on hover and dips on press — for artwork and tiles.
struct HoverLiftStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { HoverLiftBody(configuration: configuration) }
}
private struct HoverLiftBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hover = false
    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : (hover ? 1.035 : 1))
            .shadow(color: .black.opacity(hover ? 0.35 : 0), radius: 8, y: 4)
            .animation(Motion.snappy, value: configuration.isPressed)
            .animation(Motion.snappy, value: hover)
            .onHover { hover = $0 }
    }
}

/// Volume on the left, transport in the centre, output on the right — the
/// same arrangement as the Now Playing module in Control Center.
private struct ControlsRow: View {
    var body: some View {
        ZStack {
            HStack {
                VolumeControl()
                Spacer()
                OutputPicker()
            }
            TransportRow()
        }
        .frame(height: IslandModel.shared.compact ? 32 : 38)
    }
}

private struct TransportRow: View {
    var body: some View {
        let media = MediaModel.shared, compact = IslandModel.shared.compact
        HStack(spacing: compact ? 8 : 14) {
            Button { media.supportsSkip15 ? media.scrub(to: max(0, media.elapsed() - 15)) : MediaEngine.shared.previous() } label: {
                Image(systemName: media.supportsSkip15 ? "gobackward.15" : "backward.fill").font(.system(size: compact ? 14 : 16, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle(size: compact ? 28 : 34)).disabled(!media.canSkip)
            .accessibilityLabel(media.supportsSkip15 ? "Back 15 seconds" : "Previous")
            Button { MediaEngine.shared.toggle(); haptic() } label: {
                Image(systemName: media.playing ? "pause.fill" : "play.fill").font(.system(size: compact ? 19 : 23, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace.offUp))
            }
            .buttonStyle(IconButtonStyle(size: compact ? 32 : 38))
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(media.playing ? "Pause" : "Play")
            Button { media.supportsSkip15 ? media.scrub(to: min(media.duration, media.elapsed() + 15)) : MediaEngine.shared.next() } label: {
                Image(systemName: media.supportsSkip15 ? "goforward.15" : "forward.fill").font(.system(size: compact ? 14 : 16, weight: .semibold))
            }
            .buttonStyle(IconButtonStyle(size: compact ? 28 : 34)).disabled(!media.canSkip)
            .accessibilityLabel(media.supportsSkip15 ? "Forward 15 seconds" : "Next")
        }
    }
}

private struct ScrubberRow: View {
    @State private var scrubbing: Double?
    var body: some View {
        let media = MediaModel.shared
        if media.duration > 0 {
            let elapsed = scrubbing ?? media.elapsed(at: Ticker.shared.now)
            HStack(spacing: 10) {
                Text(clock(elapsed)).frame(width: 38, alignment: .leading)
                CapsuleSlider(value: elapsed / max(1, media.duration), tint: .white, label: "Playback position",
                              onChange: { scrubbing = $0 * media.duration },
                              onCommit: { media.scrub(to: $0 * media.duration); scrubbing = nil })
                    .animation(scrubbing == nil ? .linear(duration: 0.5) : nil, value: elapsed)
                Text("−" + clock(media.duration - elapsed)).frame(width: 42, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(Ink.tertiary)
            .onAppear { Ticker.shared.acquire("island") }
            .onDisappear { Ticker.shared.release("island") }
        } else {
            HStack(spacing: 6) {
                Circle().fill(Color.red).frame(width: 6, height: 6)
                Text("LIVE").font(.system(size: 11, weight: .bold)).foregroundStyle(Ink.secondary)
                Spacer()
            }.frame(height: 14)
        }
    }
}

/// A speaker icon whose volume slider smoothly glides out when you rest your pointer on it
/// (~0.35 s in compact mode, always visible in Wide mode), and tucks back cleanly when you leave.
private struct VolumeControl: View {
    @State private var hovering = false
    @State private var expanded = false
    @State private var dragging = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        let system = SystemModel.shared
        let silent = system.muted || system.volume < 0.001
        let compact = IslandModel.shared.compact
        let showSlider = !compact || expanded

        HStack(spacing: showSlider ? 5 : 0) {
            Button { SystemMonitor.shared.toggleMute(); haptic() } label: {
                Image(systemName: silent ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(system.volume))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(silent ? Ink.tertiary : (showSlider ? Ink.primary : Ink.secondary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, alignment: .center)
            }
            .buttonStyle(IconButtonStyle(size: 26))
            .disabled(!system.muteSupported && !system.volumeSupported)
            .accessibilityLabel(system.muted ? "Unmute" : "Mute")

            if showSlider {
                CapsuleSlider(
                    value: silent ? 0 : Double(system.volume),
                    tint: Color.white.opacity(0.92),
                    label: "Volume",
                    onChange: {
                        dragging = true
                        SystemMonitor.shared.setVolume(Float($0))
                    },
                    onCommit: { _ in
                        dragging = false
                        if !hovering { scheduleClose() }
                    }
                )
                .frame(width: compact ? 68 : 78)
                .padding(.trailing, compact ? 7 : 0)
                .disabled(!system.volumeSupported)
                .opacity(system.volumeSupported ? 1 : 0.4)
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
            }
        }
        .background {
            if compact && expanded {
                Capsule().fill(Color.white.opacity(0.10))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6))
                    .transition(.opacity)
            }
        }
        .contentShape(Capsule())
        .onHover { over in
            hovering = over
            guard compact && system.volumeSupported else { return }
            hoverTask?.cancel()
            if over {
                if !expanded {
                    hoverTask = Task {
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        guard !Task.isCancelled else { return }
                        withAnimation(Motion.pick(Motion.morph)) { expanded = true }
                    }
                }
            } else if !dragging {
                scheduleClose()
            }
        }
        .animation(Motion.pick(Motion.morph), value: expanded)
        .help(system.volumeSupported ? "Volume \(Int(system.volume * 100))%" : (system.audioError ?? "This output has a fixed volume"))
    }

    private func scheduleClose() {
        hoverTask?.cancel()
        hoverTask = Task {
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled, !hovering, !dragging else { return }
            withAnimation(Motion.pick(Motion.morph)) { expanded = false }
        }
    }
}

/// Where sound plays. A single glyph; the menu lists every output.
private struct OutputPicker: View {
    @State private var hover = false
    var body: some View {
        let system = SystemModel.shared
        let current = system.outputs.first { $0.id == system.deviceID }
        Menu {
            Section("Output") {
                ForEach(system.outputs) { out in
                    Button {
                        Audio.setDefaultOutput(out.id); haptic()
                    } label: {
                        if out.id == system.deviceID { Label(out.name, systemImage: "checkmark") } else { Text(out.name) }
                    }
                }
            }
        } label: {
            Image(systemName: current?.symbol ?? "airplayaudio")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(hover ? Ink.primary : Ink.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hover ? Ink.fillHover : .clear))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.14), value: hover)
        .help("Playing on \(system.deviceName)")
        .accessibilityLabel("Output: \(system.deviceName)")
    }
}

// MARK: - Notifications (macOS Liquid Glass tray — sits right after Ask AI)

struct NotificationsCard: View {
    @MainActor static var height: CGFloat {
        let count = LiveCenter.shared.notices.count
        if count == 0 { return 124 }
        if count == 1 { return 132 }
        if count == 2 { return 154 }
        return 174
    }

    var body: some View {
        let live = LiveCenter.shared
        VStack(spacing: 7) {
            HStack(spacing: 6) {
                Text("Notifications")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Ink.secondary)
                if !live.notices.isEmpty {
                    Text("\(live.notices.count)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Ink.primary.opacity(0.9))
                        .padding(.horizontal, 6).frame(height: 16)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                Spacer()
                if !live.notices.isEmpty {
                    Button("Clear All") {
                        live.clearNotices()
                        haptic()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Ink.secondary)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(Ink.fill))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                    .buttonStyle(.plain)
                    .help("Clear all notifications")
                }
            }
            .frame(height: 20)

            if live.notices.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: "bell.slash.fill")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Ink.tertiary)
                    Text("No notifications")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Incoming alerts peek from the notch for 5s, then wait here.")
                        .font(.system(size: 11))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                    if !AXIsProcessTrusted() {
                        Button("Allow Accessibility Capture") {
                            live.requestBannerAccess()
                        }
                        .buttonStyle(ChipButtonStyle())
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Ink.well))
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(live.notices) { item in
                            NotificationTrayRow(notice: item)
                                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { live.markAllRead() }
    }
}

private struct NotificationTrayRow: View {
    let notice: LiveNotice
    @State private var hover = false

    var body: some View {
        let live = LiveCenter.shared
        let appIcon = NotificationAppIcons.icon(for: notice.app)

        HStack(spacing: 9) {
            Button { live.openNotice(notice) } label: {
                HStack(spacing: 9) {
                    if let appIcon {
                        Image(nsImage: appIcon)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 28, height: 28)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    } else {
                        Image(systemName: notice.symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(notice.tint)
                            .frame(width: 28, height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(notice.tint.opacity(0.16)))
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        HStack(spacing: 5) {
                            if !notice.app.isEmpty && notice.app.caseInsensitiveCompare(notice.title) != .orderedSame {
                                Text(notice.app)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Ink.tertiary)
                                    .lineLimit(1)
                                Text("·").font(.system(size: 9.5)).foregroundStyle(Ink.quaternary)
                            }
                            Text(notice.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Ink.primary)
                                .lineLimit(1)
                        }
                        if !notice.detail.isEmpty {
                            Text(notice.detail)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Ink.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if hover {
                Button { live.removeNotice(notice.id); haptic() } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                }
                .buttonStyle(IconButtonStyle(size: 18, filled: true))
                .help("Clear notification")
                .transition(.scale.combined(with: .opacity))
            } else {
                Text(ProviderUsageMonitor.shortAgo(notice.date))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Ink.tertiary)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? Ink.fillHover : Ink.well))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.white.opacity(hover ? 0.14 : 0.06), lineWidth: 0.6))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
        .help(notice.app.isEmpty ? notice.title : "Click to open \(notice.app)")
    }
}

// MARK: - Today (meetings, live activities, alarms)

enum TodayLayout {
    @MainActor static var height: CGFloat {
        let live = LiveCenter.shared, cal = CalendarModel.shared
        var h: CGFloat = 0
        let activities = min(2, live.activities.count)
        h += CGFloat(activities) * 60
        h += cal.title != nil ? 68 : 46
        h += 46                                    // alarm row
        let rows = activities + 2
        return min(300, h + CGFloat(max(0, rows - 1)) * Space.s)
    }
}

struct TodayCard: View {
    var body: some View {
        let live = LiveCenter.shared
        VStack(spacing: Space.s) {
            ForEach(live.activities.prefix(2)) { a in
                Well(vertical: 6) { ActivityRow(activity: a) }.frame(height: 60)
            }
            MeetingRow()
            AlarmRow()
            Spacer(minLength: 0)
        }
    }
}

private struct MeetingRow: View {
    var body: some View {
        let cal = CalendarModel.shared
        if let title = cal.title, let start = cal.start {
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                let live = start <= ctx.date
                Well {
                    HStack(spacing: Space.m) {
                        RoundedRectangle(cornerRadius: 2).fill(cal.color).frame(width: 4, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(live ? "Now · \(countdown(start, cal.end, now: ctx.date)) left" : "Up next · in \(countdown(start, cal.end, now: ctx.date))")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(cal.color)
                            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(range(start, cal.end)).font(.system(size: 11)).foregroundStyle(Ink.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        if let join = cal.joinURL {
                            Button { NSWorkspace.shared.open(join) } label: { Label("Join", systemImage: "video.fill") }
                                .buttonStyle(start.timeIntervalSince(ctx.date) < 900 ? ChipButtonStyle(prominent: true, tint: Ink.focus) : ChipButtonStyle())
                        } else {
                            Button { if let url = URL(string: "ical://date/\(Int(start.timeIntervalSinceReferenceDate))") { NSWorkspace.shared.open(url) } } label: {
                                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold))
                            }
                            .buttonStyle(IconButtonStyle(size: 26, filled: true)).help("Open in Calendar")
                        }
                    }
                }
                .frame(height: 68)
            }
        } else {
            Well {
                HStack(spacing: Space.m) {
                    Image(systemName: cal.connected ? "calendar.badge.checkmark" : "calendar").font(.system(size: 14, weight: .medium)).foregroundStyle(Ink.secondary).frame(width: 22)
                    Text(cal.connected ? "No more meetings this week" : (cal.denied ? "Calendar access is off" : "See your next meeting here"))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(cal.connected ? Ink.secondary : Ink.primary)
                    Spacer()
                    if !cal.connected {
                        Button(cal.denied ? "Settings" : "Connect") {
                            if cal.denied, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                            else { CalendarEngine.shared.connect() }
                        }.buttonStyle(ChipButtonStyle())
                    }
                }
            }
            .frame(height: 46)
        }
    }

    private func range(_ start: Date, _ end: Date?) -> String {
        let s = start.formatted(date: Calendar.current.isDateInToday(start) ? .omitted : .abbreviated, time: .shortened)
        guard let end else { return s }
        return s + " – " + end.formatted(date: .omitted, time: .shortened)
    }

    private func countdown(_ start: Date, _ end: Date?, now: Date) -> String {
        let target = start > now ? start : (end ?? start)
        let minutes = max(0, Int(ceil(target.timeIntervalSince(now) / 60)))
        if minutes >= 1440 { return "\(minutes / 1440)d" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }
}

private struct AlarmRow: View {
    @State private var time = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
    var body: some View {
        let live = LiveCenter.shared
        Well {
            HStack(spacing: Space.m) {
                Image(systemName: live.alarmRinging ? "alarm.waves.left.and.right.fill" : "alarm.fill")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.alarm).frame(width: 22)
                    .symbolEffect(.pulse, options: .repeating, isActive: live.alarmRinging)
                if live.alarmRinging {
                    Text("Time's up").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button("Snooze") { live.snooze() }.buttonStyle(ChipButtonStyle())
                    Button("Stop") { live.stopAlarm() }.buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.alarm))
                } else if let date = live.alarmDate {
                    Text(date.formatted(date: .omitted, time: .shortened)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text(date, style: .relative).font(.system(size: 11)).foregroundStyle(Ink.tertiary)
                    Spacer()
                    Button("Cancel") { live.stopAlarm() }.buttonStyle(ChipButtonStyle())
                } else {
                    Text("Alarm").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    DatePicker("Alarm time", selection: $time, displayedComponents: .hourAndMinute).labelsHidden().datePickerStyle(.field).controlSize(.small).fixedSize()
                    Button("Set") { live.setAlarm(LiveCenter.nextAlarm(time: time)); haptic() }.buttonStyle(ChipButtonStyle(tinted: Ink.alarm))
                }
            }
        }
        .frame(height: 46)
    }
}

// MARK: - Focus

struct FocusCard: View {
    @State private var custom = 30
    var body: some View {
        let a = Activities.shared
        if a.completed {
            HStack(spacing: Space.l) {
                Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(Ink.focus)
                    .symbolEffect(.bounce, value: a.completed)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Session complete").font(.system(size: 16, weight: .semibold))
                    Text("Nice work. Take a short break.").font(.system(size: 12)).foregroundStyle(Ink.secondary)
                }
                Spacer()
                Button("Again") { a.start(minutes: max(1, Int(a.total / 60))) }.buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.focus))
                Button("Done") { withAnimation(Motion.smooth) { a.reset() } }.buttonStyle(ChipButtonStyle())
            }
            .frame(maxHeight: .infinity)
        } else if a.hasTimer {
            let compact = IslandModel.shared.compact
            HStack(spacing: compact ? Space.m : Space.xl) {
                ZStack {
                    ProgressRing(progress: a.progress, tint: a.paused > 0 ? Ink.secondary : Ink.focus, lineWidth: compact ? 5 : 6)
                    Text(a.timerText).font(.system(size: compact ? 15 : 18, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                }
                .frame(width: compact ? 74 : 92, height: compact ? 74 : 92)
                VStack(alignment: .leading, spacing: 3) {
                    Text(a.paused > 0 ? "Paused" : "Focusing").font(.system(size: compact ? 14 : 16, weight: .semibold))
                    Text(a.paused > 0 ? "\(Int(ceil(a.remaining / 60))) min left" : "Ends at \(a.endsAt.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11.5)).foregroundStyle(Ink.secondary)
                    Spacer(minLength: 4)
                    HStack(spacing: 6) {
                        Button { a.togglePause() } label: { Image(systemName: a.paused > 0 ? "play.fill" : "pause.fill").font(.system(size: 12, weight: .semibold)) }
                            .buttonStyle(IconButtonStyle(size: 28, filled: true)).accessibilityLabel(a.paused > 0 ? "Resume" : "Pause")
                        Button("+5m") { a.extend() }.buttonStyle(ChipButtonStyle())
                        Button("End") { withAnimation(Motion.smooth) { a.reset() } }.buttonStyle(ChipButtonStyle())
                        Spacer()
                        Button { a.awake.toggle() } label: { Image(systemName: a.awake ? "cup.and.saucer.fill" : "cup.and.saucer").font(.system(size: 11)) }
                            .buttonStyle(IconButtonStyle(size: 26, filled: a.awake))
                            .foregroundStyle(a.awake ? Ink.focus : Ink.secondary)
                            .help(a.awake ? "Keeping your Mac awake" : "Keep Mac awake during the session")
                    }
                }
                .frame(height: compact ? 74 : 92)
            }
            .frame(maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    Image(systemName: "timer").symbolRenderingMode(.monochrome).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.focus)
                        .frame(width: 28, height: 28).background(Circle().fill(Ink.focus.opacity(0.15)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Focus session").font(.system(size: 13.5, weight: .semibold))
                        Text("Countdown stays beside the notch.").font(.system(size: 11)).foregroundStyle(Ink.secondary)
                    }
                    Spacer()
                }
                HStack(spacing: 5) {
                    ForEach([15, 25, 50], id: \.self) { m in
                        Button("\(m)m") { withAnimation(Motion.smooth) { a.start(minutes: m) }; haptic() }.buttonStyle(ChipButtonStyle())
                    }
                    Spacer(minLength: 2)
                    HStack(spacing: 0) {
                        Button { custom = max(5, custom - 5) } label: { Image(systemName: "minus").font(.system(size: 9.5, weight: .bold)) }.buttonStyle(IconButtonStyle(size: 24))
                        Text("\(custom)").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().frame(width: 26)
                            .contentTransition(.numericText())
                        Button { custom = min(180, custom + 5) } label: { Image(systemName: "plus").font(.system(size: 9.5, weight: .bold)) }.buttonStyle(IconButtonStyle(size: 24))
                    }
                    .background(Capsule().fill(Ink.fill))
                    .accessibilityElement(children: .contain).accessibilityLabel("Length, \(custom) minutes")
                    .animation(Motion.snappy, value: custom)
                    Button("Start") { withAnimation(Motion.smooth) { a.start(minutes: custom) }; haptic() }.buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.focus))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }
}

// MARK: - Shelf & Downloads

struct ShelfCard: View {
    @State private var hovered: URL?
    var body: some View {
        let a = Activities.shared
        let activeDL = ScreenshotWatcher.shared.activeDownload
        if a.files.isEmpty && activeDL == nil {
            VStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 20)).foregroundStyle(Ink.secondary)
                    .symbolEffect(.bounce, value: IslandModel.shared.dropTargeted)
                Text("Downloads & Shelf").font(.system(size: 13.5, weight: .semibold))
                Text(a.shelfMessage.isEmpty ? "Completed downloads, screenshots, and dropped files appear here." : a.shelfMessage)
                    .font(.system(size: 11.5)).foregroundStyle(a.shelfMessage.isEmpty ? Ink.secondary : Ink.alarm)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.white.opacity(IslandModel.shared.dropTargeted ? 0.5 : 0.16), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.white.opacity(IslandModel.shared.dropTargeted ? 0.06 : 0.02)))
            .padding(.bottom, 2)
        } else {
            VStack(spacing: 6) {
                // Clean macOS header: title + count on left, compact action pills on right
                HStack(spacing: 6) {
                    Text(a.latestShelfKind == .download || activeDL != nil ? "Downloads & Shelf" : "Shelf")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Ink.secondary)
                    if !a.files.isEmpty {
                        Text("\(a.files.count)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Ink.primary.opacity(0.9))
                            .padding(.horizontal, 6).frame(height: 16)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    Spacer()
                    if !a.files.isEmpty {
                        Button { ConvertModel.shared.stage(a.files); IslandModel.shared.select(.convert) } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "wand.and.stars").font(.system(size: 9.5, weight: .semibold))
                                Text("Convert")
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Color(red: 0.78, green: 0.64, blue: 1.0))
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(Capsule().fill(Color(red: 0.72, green: 0.54, blue: 1.0).opacity(0.16)))
                        }
                        .buttonStyle(.plain)

                        Button { a.airDrop(a.files) } label: {
                            Image(systemName: "airplayaudio").font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(IconButtonStyle(size: 20, filled: true))
                        .help("AirDrop items")

                        Button("Clear") { a.clearShelf(); haptic() }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Ink.secondary)
                            .padding(.horizontal, 8).frame(height: 20)
                            .background(Capsule().fill(Ink.fill))
                            .buttonStyle(.plain)
                            .help("Clear Shelf")
                    }
                }
                .frame(height: 20)

                // Active browser download strip (only while downloading)
                if let dl = activeDL {
                    HStack(spacing: 7) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color(red: 0.42, green: 0.74, blue: 1.0))
                            .symbolEffect(.pulse, options: .repeating)
                        Text("Downloading \(dl.displayName)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Ink.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if !dl.sizeText.isEmpty {
                            Text(dl.sizeText)
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(Color(red: 0.52, green: 0.80, blue: 1.0))
                        }
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: 0.42, green: 0.74, blue: 1.0).opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(red: 0.42, green: 0.74, blue: 1.0).opacity(0.24), lineWidth: 0.6))
                }

                // Balanced horizontal tile strip (zero button clipping)
                if !a.files.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(a.files, id: \.self) { url in
                                FileTile(url: url, hovered: hovered == url)
                                    .onHover { hovered = $0 ? url : (hovered == url ? nil : hovered) }
                                    .transition(.scale(scale: 0.75).combined(with: .opacity))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(height: 88)
                }

                // Clean full-width bottom info line
                HStack(spacing: 6) {
                    let footText: String = {
                        if !a.shelfMessage.isEmpty { return a.shelfMessage }
                        if let h = hovered {
                            let sz = ScreenshotWatcher.formattedSize(h)
                            return h.lastPathComponent + (sz.isEmpty ? "" : " · \(sz)") + " · Click to preview · Drag out"
                        }
                        if !a.latestShelfNote.isEmpty { return a.latestShelfNote }
                        return "Click to preview · Double-click to open · Drag anywhere"
                    }()
                    Text(footText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(a.shelfMessage.isEmpty ? Ink.tertiary : Ink.alarm)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 15)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct FileTile: View {
    let url: URL
    let hovered: Bool

    private var isFromDownloads: Bool {
        url.path.hasPrefix(ScreenshotWatcher.downloadsDirectory().path)
    }

    var body: some View {
        let sizeText = ScreenshotWatcher.formattedSize(url)
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 4) {
                ShelfThumb(url: url, size: 38)
                    .overlay(alignment: .bottomTrailing) {
                        if isFromDownloads {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Ink.focus)
                                .background(Circle().fill(.black).padding(1))
                                .offset(x: 2, y: 2)
                        }
                    }
                Text(url.lastPathComponent)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Ink.primary.opacity(0.92))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                Text(sizeText.isEmpty ? url.pathExtension.uppercased() : sizeText)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Ink.tertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6).padding(.vertical, 6)
            .frame(width: 84, height: 82)
            .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(hovered ? Ink.fillHover : Ink.well))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(hovered ? 0.18 : 0.07), lineWidth: 0.6))

            if hovered {
                HStack(spacing: 3) {
                    Button { Self.copyToClipboard(url); haptic() } label: { Image(systemName: "doc.on.doc").font(.system(size: 7.5, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 17, filled: true)).help("Copy to paste")
                    Button { Activities.shared.remove(url); haptic() } label: { Image(systemName: "xmark").font(.system(size: 7.5, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 17, filled: true)).help("Remove from Shelf")
                }
                .padding(4)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Motion.snappy, value: hovered)
        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
        .onTapGesture { Activities.shared.preview(url) }
        .onDrag { NSItemProvider(object: url as NSURL) }
        .contextMenu {
            Button("Copy (Ready to Paste)") { Self.copyToClipboard(url); haptic() }
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Quick Look") { Activities.shared.preview(url) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("AirDrop") { Activities.shared.airDrop([url]) }
            Button("Convert…") { ConvertModel.shared.stage([url]); IslandModel.shared.select(.convert) }
            Divider()
            Button("Remove from Shelf") { Activities.shared.remove(url) }
        }
        .help({
            sizeText.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent) · \(sizeText) (click to preview, double-click to open)"
        }())
    }

    private static func copyToClipboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        // For images (like screenshots), write both the image AND file URL so Cmd+V pastes cleanly everywhere.
        if ConvertModel.isImage(url), let img = NSImage(contentsOf: url) {
            pb.writeObjects([img, url as NSURL])
        } else {
            pb.writeObjects([url as NSURL])
        }
    }
}
