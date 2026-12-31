// Watches BOTH macOS's screenshot folder (com.apple.screencapture / ~/Desktop) AND ~/Downloads
// using event-driven DispatchSources (0% idle CPU). Tracks active in-progress downloads cleanly
// (opening straight to Shelf when you hover the notch) and stages finished downloads & screenshots
// at the front of Shelf with a sleek peek.

import AppKit
import Foundation
import Observation
import SwiftUI

enum ShelfArrivalKind: Equatable {
    case dropped, screenshot, download
}

struct ActiveDownload: Equatable {
    let url: URL
    let displayName: String
    let sizeText: String
}

extension P {
    static var autoCaptureScreenshots: Bool { bool("autoCaptureScreenshots", true) }
    static var autoCaptureDownloads: Bool { bool("autoCaptureDownloads", true) }
}

@MainActor @Observable
final class ScreenshotWatcher {
    static let shared = ScreenshotWatcher()

    /// Non-nil while a browser/app download (.crdownload / .download / .part) is actively writing to ~/Downloads.
    var activeDownload: ActiveDownload?

    @ObservationIgnored private var shotSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var shotURL: URL?
    @ObservationIgnored private var knownShots: Set<String> = []
    @ObservationIgnored private var seenShots: Set<String> = []
    @ObservationIgnored private var shotScanWork: DispatchWorkItem?

    @ObservationIgnored private var dlSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var dlURL: URL?
    @ObservationIgnored private var knownDownloads: Set<String> = []
    @ObservationIgnored private var seenDownloads: Set<String> = []
    @ObservationIgnored private var dlScanWork: DispatchWorkItem?
    @ObservationIgnored private var activePollTimer: Timer?

    nonisolated private static let inProgressExts: Set<String> = ["download", "crdownload", "part", "partial", "filepart", "opdownload", "tmp", "aria2"]

    func start() {
        sync()
    }

    func stop() {
        stopScreenshots()
        stopDownloads()
    }

    func sync() {
        if P.autoCaptureScreenshots { startScreenshots() } else { stopScreenshots() }
        if P.autoCaptureDownloads { startDownloads() } else { stopDownloads() }
    }

    // MARK: - Screenshot Watcher

    private func startScreenshots() {
        let dir = Self.screenshotDirectory()
        if shotURL == dir && shotSource != nil { return }
        stopScreenshots()

        shotURL = dir
        knownShots = Self.listFiles(in: dir)
        seenShots.formUnion(knownShots)

        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleShotScan() }
        }
        src.setCancelHandler { [fd] in close(fd) }
        shotSource = src
        src.resume()
    }

    private func stopScreenshots() {
        shotScanWork?.cancel(); shotScanWork = nil
        shotSource?.cancel(); shotSource = nil
        shotURL = nil
    }

    private func scheduleShotScan() {
        shotScanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanForNewScreenshots() }
        shotScanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func scanForNewScreenshots() {
        guard P.autoCaptureScreenshots, !Activities.shared.privacy, let dir = shotURL else { return }
        let current = Self.listFiles(in: dir)
        let added = current.subtracting(knownShots)
        knownShots = current

        let now = Date()
        var captured: [URL] = []
        for name in added.sorted() where !seenShots.contains(name) {
            let url = dir.appendingPathComponent(name)
            guard Self.looksLikeScreenshot(url, now: now) else { continue }
            seenShots.insert(name)
            captured.append(url)
        }
        guard !captured.isEmpty else { return }

        let first = captured[0]
        let sizeStr = Self.formattedSize(first)
        let note = captured.count == 1
            ? "Screenshot · \(first.lastPathComponent)\(sizeStr.isEmpty ? "" : " · \(sizeStr)")"
            : "\(captured.count) screenshots added"
        Activities.shared.stageFront(captured, kind: .screenshot, note: note)
        haptic(.alignment)
        IslandModel.shared.showPeek(.shelf, seconds: 3.6)
    }

    // MARK: - Downloads Watcher

    private func startDownloads() {
        let dir = Self.downloadsDirectory()
        if dlURL == dir && dlSource != nil { return }
        stopDownloads()

        dlURL = dir
        knownDownloads = Self.listFiles(in: dir)
        seenDownloads.formUnion(knownDownloads)

        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleDownloadScan() }
        }
        src.setCancelHandler { [fd] in close(fd) }
        dlSource = src
        src.resume()
    }

    private func stopDownloads() {
        dlScanWork?.cancel(); dlScanWork = nil
        activePollTimer?.invalidate(); activePollTimer = nil
        dlSource?.cancel(); dlSource = nil
        dlURL = nil
        activeDownload = nil
    }

    private func scheduleDownloadScan() {
        dlScanWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scanForCompletedDownloads() }
        dlScanWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func scanForCompletedDownloads() {
        guard P.autoCaptureDownloads, !Activities.shared.privacy, let dir = dlURL else { return }
        let current = Self.listFiles(in: dir)
        let added = current.subtracting(knownDownloads)
        knownDownloads = current
        let now = Date()

        // 1. Check if a browser download is actively in progress right now (.crdownload / .download / .part).
        refreshActiveDownload(in: dir, names: current, now: now)

        // 2. Stage any newly finished downloads.
        var completed: [URL] = []
        for name in added.sorted() where !seenDownloads.contains(name) {
            let url = dir.appendingPathComponent(name)
            if P.autoCaptureScreenshots && dir == shotURL && Self.looksLikeScreenshot(url, now: now) { continue }
            guard Self.looksLikeCompletedDownload(url, now: now) else { continue }
            seenDownloads.insert(name)
            completed.append(url)
        }
        guard !completed.isEmpty else { return }

        let first = completed[0]
        let sizeStr = Self.formattedSize(first)
        let note = completed.count == 1
            ? "Downloaded \(first.lastPathComponent)\(sizeStr.isEmpty ? "" : " · \(sizeStr)")"
            : "Downloaded \(completed.count) files"
        Activities.shared.stageFront(completed, kind: .download, note: note)
        haptic(.alignment)
        IslandModel.shared.showPeek(.shelf, seconds: 4.0)
    }

    private func refreshActiveDownload(in dir: URL, names: Set<String>, now: Date) {
        var newest: (ActiveDownload, Date)?
        for name in names {
            let url = dir.appendingPathComponent(name)
            guard let cleanName = Self.inProgressDownloadName(url) else { continue }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
            let mod = vals?.contentModificationDate ?? vals?.creationDate ?? .distantPast
            guard abs(now.timeIntervalSince(mod)) < 60 else { continue }
            let dl = ActiveDownload(url: url, displayName: cleanName, sizeText: Self.formattedSize(url))
            if newest == nil || mod > newest!.1 { newest = (dl, mod) }
        }
        let found = newest?.0
        if activeDownload != found {
            withAnimation(Motion.pick(Motion.snappy)) { activeDownload = found }
            if found != nil {
                // Point hover right to Shelf while downloading, without freezing any closed-notch badge.
                IslandModel.shared.noteAttention(.shelf, seconds: 120)
            }
        }
        if found != nil {
            if activePollTimer == nil {
                let t = Timer(timeInterval: 1.5, repeats: true) { _ in
                    MainActor.assumeIsolated { ScreenshotWatcher.shared.pollActiveDownload() }
                }
                RunLoop.main.add(t, forMode: .common)
                activePollTimer = t
            }
        } else {
            activePollTimer?.invalidate()
            activePollTimer = nil
        }
    }

    private func pollActiveDownload() {
        guard let dir = dlURL else { activePollTimer?.invalidate(); activePollTimer = nil; return }
        refreshActiveDownload(in: dir, names: Self.listFiles(in: dir), now: Date())
    }

    // MARK: - Classification & Helpers

    static func screenshotDirectory() -> URL {
        if let raw = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location"), !raw.isEmpty {
            let expanded = (raw as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    static func downloadsDirectory() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    private static func listFiles(in dir: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return Set(names.filter { !$0.hasPrefix(".") })
    }

    /// Returns a clean display filename when `url` is an in-progress browser download (e.g. `archive.zip.crdownload` -> `archive.zip`).
    nonisolated static func inProgressDownloadName(_ url: URL) -> String? {
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        let ext = url.pathExtension.lowercased()
        guard inProgressExts.contains(ext) else { return nil }
        let stripped = url.deletingPathExtension().lastPathComponent
        return stripped.isEmpty ? name : stripped
    }

    nonisolated static func looksLikeScreenshot(_ url: URL, now: Date = Date()) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ["png", "jpg", "jpeg", "heic", "tiff", "pdf"].contains(ext) else { return false }
        guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey]),
              (vals.fileSize ?? 0) > 100 else { return false }

        let latest = max(vals.creationDate ?? .distantPast, vals.contentModificationDate ?? .distantPast)
        let age = abs(now.timeIntervalSince(latest))

        if getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 {
            return age < 60
        }
        guard age < 30 else { return false }
        let name = url.lastPathComponent.lowercased()
        return name.hasPrefix("screenshot") || name.hasPrefix("screen shot") || name.hasPrefix("cleanshot")
    }

    nonisolated static func looksLikeCompletedDownload(_ url: URL, now: Date = Date()) -> Bool {
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix(".") else { return false }
        let ext = url.pathExtension.lowercased()
        guard !inProgressExts.contains(ext) else { return false }

        guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]) else {
            return false
        }
        let isDir = vals.isDirectory ?? false
        let isPkg = vals.isPackage ?? false
        if isDir && !isPkg { return false }
        if !isPkg && (vals.fileSize ?? 0) <= 0 { return false }

        let latest = max(vals.creationDate ?? .distantPast, vals.contentModificationDate ?? .distantPast)
        return abs(now.timeIntervalSince(latest)) < 90
    }

    nonisolated static func formattedSize(_ url: URL) -> String {
        guard let vals = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let bytes = vals.fileSize, bytes > 0 else { return "" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Cached visual thumbnail for images/screenshots in the Shelf, falling back to Finder FileIcon for other files.
struct ShelfThumb: View {
    @MainActor private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 80
        return c
    }()

    @MainActor private static func preview(_ url: URL) -> NSImage? {
        guard ConvertModel.isImage(url) else { return nil }
        let key = url.path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key)
        return img
    }

    let url: URL
    var size: CGFloat
    var body: some View {
        if let img = Self.preview(url) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
        } else {
            FileIcon(url: url, size: size)
        }
    }
}
