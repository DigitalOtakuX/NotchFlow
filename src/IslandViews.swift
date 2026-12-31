// The island itself: one surface that morphs between three states.
//
//   compact  — sits in the menu bar. Live activities sit in two "wings"
//              either side of the (real or virtual) notch.
//   peek     — grows a little to say something (new song, a device, a
//              notice), then settles back without being asked.
//   expanded — the full card, with tabs for each activity.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct IslandRoot: View {
    var body: some View {
        IslandView()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.colorScheme, .dark)
    }
}

struct IslandView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var morphNS

    var body: some View {
        let model = IslandModel.shared
        let mode = model.displayMode
        let size = model.targetSize
        let shape = IslandShape(flare: model.flare, radius: model.cornerRadius)
        let anim = Motion.pick(mode == .compact ? Motion.shrink : Motion.grow)
        let mediaMorph = MediaModel.shared.active && (model.tab == .media || mode != .expanded)

        ZStack(alignment: .top) {
            switch mode {
            case .compact:
                CompactContent(ns: morphNS)
                    .transition(mediaMorph ? .opacity : .materialize)
            case .peek:
                PeekContent(ns: morphNS)
                    .transition(mediaMorph ? .opacity : .materialize)
            case .expanded:
                ExpandedContent(ns: morphNS)
                    .transition(mediaMorph ? .opacity : .materialize)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .background { surface(shape, mode: mode) }
        .clipShape(shape)
        .overlay { rim(shape, mode: mode) }
        .shadow(color: .black.opacity(shadowOpacity(mode)), radius: mode == .compact ? 8 : 22, y: mode == .compact ? 3 : 10)
        .scaleEffect(model.hovering && mode == .compact && !Motion.reduceMotion ? 1.03 : 1, anchor: .top)
        .offset(x: model.nudge)
        .padding(.top, model.topInset)
        .contentShape(shape)
        .onTapGesture { if mode != .expanded && LiveCenter.shared.visible == nil { IslandController.shared?.expand(pinned: true) } }
        .onDrop(of: DroppedFiles.types, delegate: IslandDropDelegate(width: size.width))
        .animation(anim, value: size)
        .animation(anim, value: mode)
        .animation(anim, value: model.topInset)
        .animation(anim, value: model.hovering)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("NotchFlow island")
    }

    private func shadowOpacity(_ mode: IslandMode) -> Double {
        if mode != .compact { return 0.42 }
        return IslandModel.shared.style == .floating ? 0.28 : 0
    }

    @ViewBuilder private func surface(_ shape: IslandShape, mode: IslandMode) -> some View {
        let style = IslandModel.shared.style
        if style == .notch || reduceTransparency {
            shape.fill(Color.black)
        } else {
            // Keep BlackGlass mounted continuously across compact ↔ expanded so the Liquid Glass
            // backdrop is ALWAYS pre-warmed and fills on frame 1 (zero hollow-edge lag!).
            ZStack(alignment: .top) {
                BlackGlass(shape: shape, density: 0.62)
                if style == .glass {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black.opacity(0.92), location: 0.45),
                        .init(color: .black.opacity(0.0), location: 1.0),
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: IslandModel.shared.geometry.barHeight + 34)
                    // Pure black veil while closed; dissolves smoothly into Liquid Glass as the island grows.
                    shape.fill(Color.black)
                        .opacity(mode == .compact ? 1 : 0)
                }
            }
        }
    }

    @ViewBuilder private func rim(_ shape: IslandShape, mode: IslandMode) -> some View {
        let style = IslandModel.shared.style
        let clarity = IslandModel.shared.glassClarity
        let showGlassRim = style == .floating || mode != .compact
        Group {
            if IslandModel.shared.dropTargeted {
                shape.stroke(Color.white.opacity(0.55), lineWidth: 1.5)
            } else if !AgentMonitor.shared.pendingApprovals.isEmpty {
                shape.stroke(Ink.alarm.opacity(0.75), lineWidth: 1.2)
            } else if style == .notch {
                shape.stroke(Color.white.opacity(mode == .compact ? 0 : 0.08), lineWidth: 0.6)
            } else {
                // Always mounted; smoothly fades in with the glass fill rather than flashing ahead of it.
                shape.stroke(LinearGradient(stops: [
                    .init(color: Color.white.opacity(style == .glass ? 0.0 : 0.28), location: 0.0),
                    .init(color: Color.white.opacity(style == .glass ? 0.05 : 0.14), location: 0.38),
                    .init(color: Color.white.opacity(0.16 + clarity * 0.12), location: 1.0),
                ], startPoint: .top, endPoint: .bottom), lineWidth: 0.85)
                .opacity(showGlassRim ? 1 : 0)
            }
        }
    }
}

// MARK: - Compact

struct CompactContent: View {
    var ns: Namespace.ID
    var body: some View {
        let model = IslandModel.shared
        let kind = model.compactKind
        let wing = model.restingWing(for: kind)
        HStack(spacing: 0) {
            HStack(spacing: 0) { leading(kind); Spacer(minLength: 0) }
                .padding(.leading, model.restingPadding).frame(width: wing).clipped()
            center(kind).frame(width: model.restingBaseWidth).clipped()
            HStack(spacing: 0) { Spacer(minLength: 0); trailing(kind) }
                .padding(.trailing, model.restingPadding).frame(width: wing).clipped()
        }
        .padding(.horizontal, model.flare)
        .frame(height: model.restHeight)
        .foregroundStyle(Ink.primary)
        .background {
            if kind == .hud, model.hud == .battery, model.hudCharging, P.livingLightPower {
                LiquidLevel(level: model.hudValue).transition(.opacity)
            }
        }
        .clipped()
        .animation(Motion.pick(Motion.morph), value: kind)
    }

    private var pop: AnyTransition { .scale(scale: 0.4).combined(with: .opacity) }

    @ViewBuilder private func leading(_ kind: CompactKind) -> some View {
        let media = MediaModel.shared
        switch kind {
        case .media:
            // Smoothly morphs down into the expanded album artwork via matchedGeometryEffect.
            Group {
                if let art = media.artwork, !media.artworkIsIcon {
                    ArtworkView(image: art, size: 17, radius: 4, badge: false)
                } else {
                    AppIconView(icon: media.appIcon, fallback: media.artwork, size: 16)
                }
            }
            .matchedGeometryEffect(id: "mediaArt", in: ns)
            .transition(pop)
        case .hud:
            Image(systemName: hudSymbol, variableValue: IslandModel.shared.hud == .volume ? IslandModel.shared.hudValue : nil).font(.system(size: 12, weight: .semibold))
                .contentTransition(.symbolEffect(.replace)).frame(width: 20).transition(pop)
        case .deviceConnect:
            if let d = DevicesModel.shared.connectingDevice {
                Image(systemName: d.symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .symbolEffect(.pulse, options: .repeating)
                    .transition(pop)
            }
        case .agentApproval:
            Image(systemName: "exclamationmark.shield.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.alarm)
                .symbolEffect(.pulse, options: .repeating).transition(pop)
        case .converting:
            ProgressRing(progress: ConvertModel.shared.progress, tint: Color(red: 0.72, green: 0.54, blue: 1.0), lineWidth: 2.2)
                .frame(width: 14, height: 14).transition(pop)
        case .agents:
            let top = AgentMonitor.shared.allRunningTasks.first
            Image(systemName: top?.kind.symbol ?? "atom")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(top?.kind.tint ?? Color(red: 0.42, green: 0.72, blue: 1.0))
                .symbolEffect(.pulse, options: .repeating)
                .transition(pop)
        case .timer:
            ProgressRing(progress: Activities.shared.progress, tint: Ink.focus, lineWidth: 2.4).frame(width: 14, height: 14).transition(pop)
        case .activity:
            if let a = LiveCenter.shared.activities.first {
                Image(systemName: a.symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.focus).transition(pop)
            }
        case .alarm:
            Image(systemName: "alarm.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.alarm)
                .symbolEffect(.pulse, options: .repeating)
        case .drop:
            DropCompactLeading().transition(pop)
        case .meeting:
            Image(systemName: "calendar").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(CalendarModel.shared.color).transition(pop)
        case .task:
            Image(systemName: "circle").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.focus)
        case .shelf:
            Image(systemName: "tray.full.fill").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Ink.secondary)
        case .privacy:
            if IslandModel.shared.geometry.hasNotch {
                Image(systemName: "eye.slash.fill").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Ink.tertiary)
            }
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder private func trailing(_ kind: CompactKind) -> some View {
        let model = IslandModel.shared
        switch kind {
        case .media:
            MediaVisualizer(width: 15, height: 11, bars: 4)
                .matchedGeometryEffect(id: "mediaWave", in: ns)
                .transition(pop)
        case .hud:
            if model.hud == .battery {
                Text("\(Int((model.hudValue * 100).rounded()))%").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(model.hudCharging ? Ink.focus : Ink.primary)
            } else {
                HUDBar(value: model.hudValue).frame(width: 34, height: 4)
            }
        case .deviceConnect:
            if let d = DevicesModel.shared.connectingDevice {
                if let level = d.single ?? d.lowest {
                    Text("\(level)%")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(level <= 20 ? Color.red : Ink.focus)
                        .transition(pop)
                } else {
                    Image(systemName: d.transportSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.42, green: 0.74, blue: 1.0))
                        .symbolEffect(.pulse, options: .repeating)
                        .transition(pop)
                }
            }
        case .agentApproval:
            Text("Allow?").font(.system(size: 11.5, weight: .bold, design: .rounded)).foregroundStyle(Ink.alarm).transition(pop)
        case .converting:
            Text("\(Int((ConvertModel.shared.progress * 100).rounded()))%").font(.system(size: 11.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Color(red: 0.72, green: 0.54, blue: 1.0)).contentTransition(.numericText()).transition(pop)
        case .agents:
            TimelineView(.periodic(from: .now, by: 1.0)) { _ in
                let running = AgentMonitor.shared.allRunningTasks
                let tint = running.first?.kind.tint ?? Ink.focus
                Text(running.count > 1 ? "\(running.count) live" : (running.first?.elapsedText ?? "1"))
                    .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint)
            }
            .transition(pop)
        case .timer:
            Text(Activities.shared.completed ? "Done" : Activities.shared.timerText)
                .font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Activities.shared.paused > 0 ? Ink.secondary : Ink.focus)
                .contentTransition(.numericText(countsDown: true))
        case .activity:
            if let a = LiveCenter.shared.activities.first {
                Text(a.shortValue).font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(Ink.focus).contentTransition(.numericText())
            }
        case .alarm:
            Waveform(playing: true, color: Ink.alarm, bars: 3).frame(width: 14, height: 12)
        case .task:
            if model.geometry.hasNotch {
                Text(Activities.shared.task).font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(Ink.secondary)
            } else {
                Button { withAnimation(Motion.smooth) { Activities.shared.taskPinned = false } } label: {
                    Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                }.buttonStyle(IconButtonStyle(size: 18)).help("Done")
            }
        case .drop:
            DropCompactTrailing().transition(pop)
        case .meeting:
            Text(CalendarModel.shared.minutesAway.map { $0 == 0 ? "Now" : "\($0)m" } ?? "").font(.system(size: 12, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Ink.secondary).contentTransition(.numericText(countsDown: true))
        case .shelf:
            Text("\(Activities.shared.files.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.secondary)
        case .idle, .privacy:
            EmptyView()
        }
    }

    @ViewBuilder private func center(_ kind: CompactKind) -> some View {
        let model = IslandModel.shared
        if model.geometry.hasNotch {
            Color.clear
        } else {
            switch kind {
            case .privacy:
                Image(systemName: "eye.slash.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.tertiary)
            case .task:
                Text(Activities.shared.task).font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(Ink.primary).padding(.horizontal, 4)
            case .meeting:
                Text(CalendarModel.shared.title ?? "").font(.system(size: 12, weight: .medium)).lineLimit(1).foregroundStyle(Ink.primary).padding(.horizontal, 4)
            case .idle where P.idleClock:
                TimelineView(.everyMinute) { ctx in
                    Text(ctx.date, format: .dateTime.hour().minute()).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(Ink.secondary)
                }
            default:
                Color.clear
            }
        }
    }

    private var hudSymbol: String {
        let model = IslandModel.shared
        switch model.hud {
        case .volume:
            if SystemModel.shared.muted || model.hudValue < 0.001 { return "speaker.slash.fill" }
            return "speaker.wave.3.fill"
        case .brightness: return model.hudValue < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .battery: return model.hudCharging ? "bolt.fill" : SystemModel.shared.batterySymbol
        case .none: return "circle"
        }
    }
}

struct HUDBar: View {
    var value: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(Color.white).frame(width: max(4, geo.size.width * max(0, min(1, value))))
            }
        }
        .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.86), value: value)
        .accessibilityLabel("Level \(Int(value * 100)) percent")
    }
}

// MARK: - Peek

struct PeekContent: View {
    var ns: Namespace.ID
    var body: some View {
        let model = IslandModel.shared
        let isNotice = LiveCenter.shared.visible != nil && model.peek != .privacy
        VStack(spacing: 0) {
            if model.style != .floating { Color.clear.frame(height: model.geometry.barHeight) }
            Group {
                if model.peek == .privacy { PrivacyPeekRow() }
                else if let notice = LiveCenter.shared.visible { NoticeRow(notice: notice) }
                else if model.peek == .agentDone { AgentDonePeekRow() }
                else if model.peek == .shelf { ShelfPeekRow() }
                else if model.peek == .device { DevicePeekRow() }
                else if model.peek == .activity, let a = LiveCenter.shared.activities.first { ActivityRow(activity: a, compact: true) }
                else if model.peek == .drop { DropPeekRow() }
                else { TrackPeekRow(ns: ns) }
            }
            .padding(.horizontal, Space.l + model.flare)
            .frame(height: isNotice ? 64 : 54)
        }
        .foregroundStyle(Ink.primary)
    }
}

private struct TrackPeekRow: View {
    var ns: Namespace.ID
    var body: some View {
        let media = MediaModel.shared
        HStack(spacing: Space.m) {
            ArtworkView(image: media.artwork, appIcon: media.appIcon, size: 38, radius: 9, badge: false, glow: true)
                .matchedGeometryEffect(id: "mediaArt", in: ns)
            VStack(alignment: .leading, spacing: 1) {
                Text(media.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(media.displayArtist).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            MediaVisualizer(width: 20, height: 15, bars: 4)
                .matchedGeometryEffect(id: "mediaWave", in: ns)
        }
    }
}

private struct NoticeRow: View {
    let notice: LiveNotice
    @State private var hover = false

    var body: some View {
        let live = LiveCenter.shared
        let appIcon = NotificationAppIcons.icon(for: notice.app)

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { live.openVisible() } label: {
                    HStack(spacing: 10) {
                        Group {
                            if let appIcon {
                                Image(nsImage: appIcon)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: 34, height: 34)
                                    .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                            } else {
                                Image(systemName: notice.symbol)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(notice.tint)
                                    .frame(width: 34, height: 34)
                                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(notice.tint.opacity(0.18)))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                            }
                        }

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                if !notice.app.isEmpty && notice.app.caseInsensitiveCompare(notice.title) != .orderedSame {
                                    Text(notice.app)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(Ink.tertiary)
                                        .lineLimit(1)
                                    Text("·").font(.system(size: 10)).foregroundStyle(Ink.quaternary)
                                }
                                Text(notice.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(Ink.primary)
                                    .lineLimit(1)
                            }
                            if !notice.detail.isEmpty {
                                Text(notice.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Ink.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if notice.kind == "alarm" {
                    Button("Stop") { live.stopAlarm() }
                        .buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.alarm))
                } else {
                    Button { live.closeVisible() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(hover ? Ink.primary : Ink.secondary)
                    }
                    .buttonStyle(IconButtonStyle(size: 22, filled: true))
                    .help("Close notification")
                }
            }
            .frame(maxHeight: .infinity)

            // Subtle 5-second macOS countdown hairline (pauses smoothly while hovering to read or close).
            if notice.kind != "alarm" {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: live.visiblePaused)) { ctx in
                    let frac = live.remainingFraction(at: ctx.date)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.08))
                            Capsule()
                                .fill(Color.white.opacity(live.visiblePaused ? 0.55 : 0.36))
                                .frame(width: geo.size.width * frac)
                        }
                    }
                    .frame(height: 2)
                }
                .padding(.bottom, 5)
            }
        }
        .onHover { h in
            hover = h
            live.setPeekHover(h)
        }
    }
}

private struct PrivacyPeekRow: View {
    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: "eye.slash.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.primary)
                .frame(width: 36, height: 36).background(Circle().fill(Ink.fill))
            VStack(alignment: .leading, spacing: 1) {
                Text(Activities.shared.privacy ? "Privacy on" : "Privacy off").font(.system(size: 13, weight: .semibold))
                Text(PrivacyGuard.shared.reason.map { "\($0) · titles and notes hidden" } ?? "Titles and notes hidden")
                    .font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
            Spacer()
        }
    }
}

private struct AgentDonePeekRow: View {
    var body: some View {
        let ev = AgentMonitor.shared.latestDonePeek ?? AgentMonitor.shared.recentEvents.first
        let failed = ev?.failed ?? false
        let tint = failed ? Ink.alarm : Ink.focus
        HStack(spacing: Space.m) {
            Image(systemName: failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tint.opacity(0.18)))
            VStack(alignment: .leading, spacing: 1) {
                Text(ev?.name ?? "AI Task")
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(ev?.detail ?? "Work done")
                    .font(.system(size: 12))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(failed ? "Error" : "Done")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, 8).frame(height: 22)
                .background(Capsule().fill(tint.opacity(0.16)))
        }
    }
}

private struct ShelfPeekRow: View {
    var body: some View {
        let a = Activities.shared
        let shown = a.files.first ?? a.files.last
        let kind = a.latestShelfKind
        let sizeText = shown.map { ScreenshotWatcher.formattedSize($0) } ?? ""
        HStack(spacing: Space.m) {
            if let shown {
                ShelfThumb(url: shown, size: 34)
                    .overlay(alignment: .bottomTrailing) {
                        if kind == .download {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Ink.focus)
                                .background(Circle().fill(.black).padding(1))
                                .offset(x: 3, y: 3)
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 1) {
                let heading: String = {
                    switch kind {
                    case .download: return "Download complete"
                    case .screenshot: return "Screenshot in Shelf"
                    case .dropped: return shown.map { ConvertModel.isImage($0) ? "Image in Shelf" : "Added to Shelf" } ?? "Added to Shelf"
                    }
                }()
                Text(heading).font(.system(size: 13, weight: .semibold))
                let sub = (shown?.lastPathComponent ?? "") + (sizeText.isEmpty ? "" : " · \(sizeText)")
                Text(sub).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if kind == .download {
                Text("Done")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Ink.focus)
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(Capsule().fill(Ink.focus.opacity(0.16)))
            }
        }
    }
}

struct ActivityRow: View {
    let activity: LiveActivity
    var compact = false
    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: activity.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(Ink.focus)
                .frame(width: 36, height: 36).background(Circle().fill(Ink.focus.opacity(0.16)))
                .overlay(alignment: .bottomTrailing) {
                    if activity.source == .iphone {
                        Image(systemName: "iphone").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.primary)
                            .frame(width: 15, height: 15).background(Circle().fill(Color(white: 0.2))).offset(x: 3, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.app).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.tertiary).lineLimit(1)
                Text(activity.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if !activity.detail.isEmpty && !compact {
                    Text(activity.detail).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let p = activity.progress {
                ProgressRing(progress: p, tint: Ink.focus, lineWidth: 3).frame(width: 24, height: 24)
            } else {
                Text(activity.shortValue).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(Ink.focus)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if activity.source == .iphone { IPhoneActivityBridge.shared.openIPhoneMirroring() } }
    }
}

// MARK: - Expanded

struct ExpandedContent: View {
    var ns: Namespace.ID
    var body: some View {
        let model = IslandModel.shared
        VStack(spacing: 0) {
            // Pure dark top notch safe area — zero cluttering header buttons, matching DynamicBar.
            Color.clear.frame(height: model.expandedTop)
            ZStack {
                if model.dropTargeted {
                    DragTargets().transition(.materialize)
                } else {
                    card(model.tab)
                        .id(model.tab)
                        .transition(.asymmetric(
                            insertion: .move(edge: model.tabForward ? .trailing : .leading).combined(with: .opacity),
                            removal: .move(edge: model.tabForward ? .leading : .trailing).combined(with: .opacity)))
                }
            }
            .frame(height: model.expandedContentHeight)
            .padding(.top, 4)
            .clipped()
            // Whisper-quiet DynamicBar page dots at the bottom (swipe left/right with two fingers, or click a dot).
            PageDots()
                .frame(height: model.expandedFooter)
            TipLine()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, model.cardInset + model.flare)
        .foregroundStyle(Ink.primary)
        .contextMenu {
            Button(model.pinned ? "Unpin Island" : "Keep Open") { withAnimation(Motion.snappy) { model.pinned.toggle() } }
            Divider()
            Button("Floating Note (⌃⌥N)") { NoteWindow.shared.show() }
            Button("Devices & Battery") { model.select(.devices) }
            Button("Shortcuts") { model.select(.help) }
            Divider()
            Button("Settings…") { AppDelegate.shared?.openSettings() }
        }
    }

    @ViewBuilder private func card(_ tab: IslandTab) -> some View {
        if Activities.shared.privacy && [.today, .notifications, .recent, .spaces, .clips].contains(tab) {
            PrivateCard()
        } else {
            switch tab {
            case .media: MediaCard(ns: ns)
            case .today: TodayCard()
            case .focus: FocusCard()
            case .notifications: NotificationsCard()
            case .agents: AgentsCard()
            case .spaces: SpacesCard()
            case .shelf: ShelfCard()
            case .drop: DropCard()
            case .convert: ConvertCard()
            case .recent: RecentCard()
            case .clips: ClipsCard()
            case .devices: DevicesCard()
            case .help: Help.Card()
            }
        }
    }
}

/// Minimal DynamicBar-style page dots at the bottom of the island.
/// Swipe left/right with two fingers to glide between pages, or tap any dot directly.
private struct PageDots: View {
    var body: some View {
        let model = IslandModel.shared
        let pages = IslandTab.bar
        HStack(spacing: 6) {
            ForEach(pages) { page in
                PageDot(page: page, selected: model.tab == page)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PageDot: View {
    let page: IslandTab
    let selected: Bool
    @State private var hover = false

    private var activeTint: Color? {
        guard !selected else { return nil }
        switch page {
        case .agents:
            if !AgentMonitor.shared.pendingApprovals.isEmpty { return Ink.alarm }
            if AgentMonitor.shared.totalRunningCount > 0 { return Ink.focus }
            return nil
        case .notifications:
            return LiveCenter.shared.unreadCount > 0 ? Color(red: 0.45, green: 0.78, blue: 1.0) : nil
        case .focus:
            return Activities.shared.hasTimer ? Ink.focus : nil
        default:
            return nil
        }
    }

    var body: some View {
        Button { IslandModel.shared.select(page); haptic(.alignment) } label: {
            Capsule()
                .fill(selected ? Color.white.opacity(0.92) : (activeTint ?? Color.white.opacity(hover ? 0.55 : 0.24)))
                .frame(width: selected ? 14 : 5, height: 5)
                .padding(.vertical, 6)
                .padding(.horizontal, 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(page.title)
        .onHover { hover = $0 }
        .animation(Motion.snappy, value: selected)
        .animation(.easeOut(duration: 0.12), value: hover)
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Shared pieces

struct AppIconView: View {
    var icon: NSImage?
    var fallback: NSImage?
    var size: CGFloat
    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable().interpolation(.high) }
            else if let fallback { Image(nsImage: fallback).resizable().scaledToFill().clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)) }
            else { Image(systemName: "music.note").font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(Ink.secondary) }
        }
        .frame(width: size, height: size)
    }
}

struct ArtworkView: View {
    var image: NSImage?
    var appIcon: NSImage?
    var size: CGFloat
    var radius: CGFloat = 12
    var badge = true
    var glow = false
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            art
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                .background {
                    // The artwork's own colours bleed softly behind it, like Apple Music.
                    if glow, let image {
                        Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size)
                            .blur(radius: size * 0.32).opacity(0.55).offset(y: size * 0.08)
                    }
                }
            if badge, image != nil, let appIcon {
                Image(nsImage: appIcon).resizable().interpolation(.high)
                    .frame(width: size * 0.36, height: size * 0.36)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .offset(x: size * 0.1, y: size * 0.1)
            }
        }
    }

    @ViewBuilder private var art: some View {
        if let image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
        } else {
            ZStack {
                LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.06)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if let appIcon { Image(nsImage: appIcon).resizable().frame(width: size * 0.55, height: size * 0.55) }
                else { Image(systemName: "music.note").font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(Ink.tertiary) }
            }
        }
    }
}

struct FileIcon: View {
    /// Reading an icon from disk on every redraw is slow, so each is read once.
    @MainActor private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 200; return c }()
    @MainActor private static func icon(_ url: URL) -> NSImage {
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        if FileManager.default.fileExists(atPath: url.path) { cache.setObject(image, forKey: key) }
        return image
    }
    let url: URL
    var size: CGFloat
    var body: some View {
        Image(nsImage: Self.icon(url)).resizable().interpolation(.high).frame(width: size, height: size)
    }
}

struct PrivateCard: View {
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "eye.slash.fill").font(.system(size: 20)).foregroundStyle(Ink.tertiary)
            Text(PrivacyGuard.shared.reason.map { "Hidden during \($0.lowercased())" } ?? "Hidden while Privacy is on").font(.system(size: 13, weight: .semibold))
            Button("Show") { PrivacyGuard.shared.manualToggle(); withAnimation(Motion.smooth) { Activities.shared.privacy = false } }.buttonStyle(ChipButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EmptyCard: View {
    var symbol: String
    var title: String
    var detail: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: Space.l) {
            Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(Ink.secondary)
                .frame(width: 52, height: 52).background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Ink.fill))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let actionTitle, let action { Button(actionTitle, action: action).buttonStyle(ChipButtonStyle()) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
