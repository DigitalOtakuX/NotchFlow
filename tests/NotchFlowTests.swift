// Regression tests for NotchFlow: Notifications 5s lifecycle, Downloads & Screenshots watcher,
// Context-aware hover opening, Universal Device classification, Drop-to-Convert, and AI Dock hooks.

import AppKit
import Foundation

@MainActor
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
    print("  ok   \(message)")
}

@MainActor
func runSyncTests() {
    // 1. Tab bar order matches NotchFlow's clean workflow
    let bar = IslandTab.bar
    check(bar.first == .media, "Now Playing is page 1")
    check(bar.contains(.notifications) && bar.contains(.shelf) && bar.contains(.focus) && bar.contains(.today) && bar.contains(.agents) && bar.contains(.drop) && bar.contains(.recent) && bar.contains(.spaces), "all core NotchFlow tabs appear in bar")
    if let mediaIdx = bar.firstIndex(of: .media), let notifIdx = bar.firstIndex(of: .notifications) {
        check(notifIdx == mediaIdx + 1, "Notifications tab sits immediately after Now Playing")
    } else {
        check(false, "Notifications tab sits immediately after Now Playing")
    }

    // 2. Agent monitor elapsed-time parser, provider usage parsers & URL routing
    check(AgentMonitor.parseEtime("00:45") == 45, "parses MM:SS etime")
    check(AgentMonitor.parseEtime("01:02:03") == 3723, "parses HH:MM:SS etime")
    check(AgentMonitor.parseEtime("2-01:00:00") == 176400, "parses DD-HH:MM:SS etime")
    check(ProviderUsageMonitor.shared.snapshots.map(\.id) == [.gemini, .claude, .chatgpt, .ollama], "monitors Gemini, Claude, ChatGPT and Ollama together")
    check(ProviderUsageMonitor.shortTokens(1_500_000) == "1.5M" && ProviderUsageMonitor.shortTokens(42_000) == "42k", "formats token counts cleanly")

    let sampleAgyJSON = """
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.92,"reset_time":"2027-01-01T22:56:59Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.72,"reset_time":"2026-12-29T09:47:11Z"}
      ]},
      {"name":"Claude and GPT models","buckets":[
        {"id":"3p-weekly","window":"weekly","remaining_fraction":1.0},
        {"id":"3p-5h","window":"5h","remaining_fraction":0.85}
      ]}
    ]}}}
    """
    let parsedAgy = ProviderUsageMonitor.parseAntigravityQuotaJSON(Data(sampleAgyJSON.utf8))
    check(parsedAgy != nil && Int(((parsedAgy?.gemini5h?.remainingFraction ?? 0) * 100).rounded()) == 72 && Int(((parsedAgy?.thirdParty5h?.remainingFraction ?? 0) * 100).rounded()) == 85, "parses official agy usage --json remaining limits")

    let sampleClaudePage = """
    Plan usage limits
    Current session
    Resets in 2 hr 15 min
    34% used
    Weekly limits
    All models
    18% used
    """
    let parsedClaude = ProviderUsageMonitor.parseVisibleUsageText(sampleClaudePage, provider: .claude)
    check(parsedClaude != nil && Int(((parsedClaude?.remainingFraction ?? 0) * 100).rounded()) == 66 && Int(((parsedClaude?.weeklyRemaining ?? 0) * 100).rounded()) == 82, "parses visible claude.ai usage text into remaining limits")

    let monitor = AgentMonitor.shared
    monitor.receiveURL(URL(string: "notchflow://agent?id=t1&name=Deploy&status=Building")!)
    check(monitor.customAgents.count == 1 && monitor.customAgents[0].name == "Deploy", "notchflow://agent adds live custom agent")
    monitor.receiveURL(URL(string: "notchflow://agent?id=t1&name=Deploy&status=Done&done=1")!)
    check(monitor.customAgents.isEmpty && monitor.recentEvents.first?.name == "Deploy", "notchflow://agent?done=1 completes custom agent")

    // 3. Adaptive sizing & browser audio filter
    let island = IslandModel.shared
    check(MediaModel.isBrowserBundle("com.google.Chrome") && MediaModel.isBrowserBundle("com.apple.Safari"), "recognizes browser bundles")
    check(!MediaModel.isBrowserBundle("com.spotify.client") && !MediaModel.isBrowserBundle("com.apple.Music"), "allows Spotify and Apple Music")
    island.mode = .expanded
    island.compact = true
    island.select(.media)
    let mediaW = island.targetSize.width
    island.select(.drop)
    check(island.targetSize.width > mediaW, "island adapts width automatically for wider cards")
    island.mode = .compact

    // 4. Universal device classification & instant wing connect indicator
    check(BTDevice.kind(name: "LG OLED TV") == .tv && BTDevice.kind(name: "Apple TV") == .tv, "classifies TVs with tv icon")
    check(BTDevice.kind(name: "MX Master 3S") == .mouse && BTDevice.kind(name: "JBL Charge 5") == .speaker, "classifies mice and speakers accurately")
    check(BTDevice.kind(name: "Sony WH-1000XM5") == .headphones && BTDevice.kind(name: "AirPods Pro") == .airpodsPro, "classifies headphones and AirPods accurately")
    let testMouse = BTDevice(id: "m1", name: "MX Master 3S", kind: .mouse, connected: true, single: 84, left: nil, right: nil, caseLevel: nil)
    DevicesModel.shared.presentConnection(testMouse, immediateWingsSeconds: 10, peekSeconds: 2)
    check(IslandModel.shared.compactKind == .deviceConnect && DevicesModel.shared.connectingDevice?.single == 84, "connecting a device immediately lights up left icon & right battery wings")
    DevicesModel.shared.connectingDevice = nil
}

MainActor.assumeIsolated { runSyncTests() }

// 5. Async tests: Drop-to-Convert, Downloads/Screenshots, Notifications 5s lifecycle, Context-aware Hover
Task { @MainActor in
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("notchflow-test-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    func makePNG(named name: String, color: NSColor) -> URL {
        let u = dir.appendingPathComponent(name)
        let img = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { rect in
            color.setFill(); rect.fill(); return true
        }
        let data = NSBitmapImageRep(data: img.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try! data.write(to: u)
        return u
    }

    let p1 = makePNG(named: "a.png", color: .systemBlue)
    let p2 = makePNG(named: "b.png", color: .systemPink)

    let conv = ConvertModel.shared
    P.set("beside", "convert.output")
    conv.stage([p1, p2])
    check(conv.availableActions.contains(.imagesToPDF) && conv.availableActions.contains(.toJPG), "offers Photos->PDF and To JPG for PNGs")

    conv.run(.toJPG)
    for _ in 0..<60 { if !conv.busy { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
    check(conv.outputs.count == 2 && conv.outputs.allSatisfy { $0.pathExtension == "jpg" && fm.fileExists(atPath: $0.path) }, "converts PNGs to JPG locally")

    conv.stage([p1, p2])
    conv.run(.imagesToPDF)
    for _ in 0..<60 { if !conv.busy { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
    let pdfOut = conv.outputs.first
    check(pdfOut?.pathExtension == "pdf" && pdfOut.map { fm.fileExists(atPath: $0.path) } == true, "merges multiple photos into one PDF")

    if let pdfOut {
        conv.stage([pdfOut])
        conv.run(.pdfToPNG)
        for _ in 0..<60 { if !conv.busy { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
        check(conv.outputs.count == 2 && conv.outputs.allSatisfy { $0.pathExtension == "png" }, "renders multi-page PDF back to PNG pages")
    }

    conv.stage([p1, p2])
    conv.run(.zipArchive)
    for _ in 0..<60 { if !conv.busy { break }; try? await Task.sleep(nanoseconds: 50_000_000) }
    check(conv.outputs.first?.pathExtension == "zip" && conv.outputs.first.map { fm.fileExists(atPath: $0.path) } == true, "zips multiple files into an archive")
    conv.clear()

    // Screenshot & Downloads detection
    let shot = makePNG(named: "Screenshot 2026-12-31 at 10.50.00.png", color: .systemTeal)
    check(ScreenshotWatcher.looksLikeScreenshot(shot), "detects freshly saved macOS screenshots")
    check(!ScreenshotWatcher.looksLikeScreenshot(p1), "ignores ordinary non-screenshot images")

    let dlDone = dir.appendingPathComponent("quarterly-report.pdf")
    try! Data("PDF bytes".utf8).write(to: dlDone)
    let dlPart = dir.appendingPathComponent("movie.mp4.crdownload")
    try! Data("partial".utf8).write(to: dlPart)
    check(ScreenshotWatcher.looksLikeCompletedDownload(dlDone), "detects completed download files")
    check(!ScreenshotWatcher.looksLikeCompletedDownload(dlPart), "ignores in-progress .crdownload temp files")
    check(ScreenshotWatcher.inProgressDownloadName(dlPart) == "movie.mp4" && ScreenshotWatcher.inProgressDownloadName(dlDone) == nil, "extracts clean filename from in-progress downloads")

    Activities.shared.stageFront([dlDone], kind: .download, note: "Downloaded quarterly-report.pdf")
    check(IslandModel.shared.compactKind != .shelf, "closed notch does not freeze on a Shelf count badge")
    Activities.shared.clearShelf()

    // Context-aware hover & 5s Notification lifecycle
    let im = IslandModel.shared
    let lc = LiveCenter.shared
    lc.clearNotices(); lc.dismissVisible()
    im.mode = .compact; im.hovering = false; im.clearPeek(); im.clearAttention()

    lc.post(title: "Close me", detail: "Dismissed before 5s", kind: "notification", app: "Messages", notify: false)
    check(lc.visible?.title == "Close me" && lc.notices.count == 1, "posting notification shows 5s notch banner")
    lc.closeVisible()
    check(lc.visible == nil && lc.notices.isEmpty, "closing banner before 5s removes it cleanly")

    lc.post(title: "Store me", detail: "Timed out after 5s", kind: "notification", app: "Mail", notify: false)
    lc.timeoutVisible()
    check(lc.visible == nil && lc.notices.first?.title == "Store me" && lc.unreadCount == 1, "5s timeout stores notification in Notifications tray")
    check(im.hoverTargetTab(consume: true) == .notifications, "hovering after 5s notification timeout opens Notifications tab")
    if let id = lc.notices.first?.id { lc.removeNotice(id) }
    check(lc.notices.isEmpty, "individual notification Clear removes single entry")

    im.showPeek(.agentDone, seconds: 4)
    im.clearPeek()
    check(im.hoverTargetTab(consume: true) == .agents, "hovering after AI work finishes opens AI Dock directly")
    check(im.hoverTargetTab(consume: true) == .media, "subsequent hover returns cleanly to Now Playing")

    print("PASS: NotchFlowTests (all core workflows verified)")
    exit(0)
}
dispatchMain()
