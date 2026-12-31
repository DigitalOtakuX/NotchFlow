// Drop-to-Convert: drag files onto the notch to convert HEIC→JPG/PNG, merge photos
// into a single PDF, compress videos for WhatsApp/sharing, extract audio, or zip —
// 100% native macOS frameworks (ImageIO, PDFKit, AVFoundation, ditto), fully offline.

import AppKit
import AVFoundation
import ImageIO
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

enum ConvertActionKind: String, Identifiable {
    case toJPG
    case toPNG
    case compactJPG
    case imagesToPDF
    case compressVideo
    case extractAudio
    case pdfToPNG
    case zipArchive

    var id: String { rawValue }
    var title: String {
        switch self {
        case .toJPG: return "To JPG"
        case .toPNG: return "To PNG"
        case .compactJPG: return "Shrink Photo"
        case .imagesToPDF: return "Photos → PDF"
        case .compressVideo: return "Compress Video"
        case .extractAudio: return "Extract Audio"
        case .pdfToPNG: return "PDF → PNG"
        case .zipArchive: return "Zip"
        }
    }
    var symbol: String {
        switch self {
        case .toJPG, .toPNG: return "photo"
        case .compactJPG: return "arrow.down.right.and.arrow.up.left"
        case .imagesToPDF: return "doc.richtext.fill"
        case .compressVideo: return "video.badge.checkmark"
        case .extractAudio: return "waveform"
        case .pdfToPNG: return "doc.on.doc"
        case .zipArchive: return "archivebox.fill"
        }
    }
    var tint: Color {
        switch self {
        case .toJPG, .toPNG, .compactJPG: return Color(red: 0.38, green: 0.78, blue: 1.0)
        case .imagesToPDF, .pdfToPNG: return Color(red: 1.0, green: 0.45, blue: 0.45)
        case .compressVideo, .extractAudio: return Color(red: 0.72, green: 0.54, blue: 1.0)
        case .zipArchive: return Ink.focus
        }
    }
}

extension P {
    static var convertOutput: String { defaults.string(forKey: "convert.output") ?? "beside" }
}

@MainActor @Observable
final class ConvertModel {
    static let shared = ConvertModel()

    var staged: [URL] = []
    var busy = false
    var progress: Double = 0
    var activeLabel = ""
    var outputs: [URL] = []
    var summary = ""
    var error: String?

    @ObservationIgnored private var currentTask: Task<Void, Never>?

    var cardHeight: CGFloat {
        if busy { return 96 }
        if !outputs.isEmpty { return 110 }
        if staged.isEmpty { return 92 }
        return 112
    }

    func stage(_ urls: [URL]) {
        let valid = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !valid.isEmpty else { return }
        staged = valid
        outputs = []
        summary = ""
        error = nil
    }

    func clear() {
        currentTask?.cancel()
        busy = false
        progress = 0
        activeLabel = ""
        staged = []
        outputs = []
        summary = ""
        error = nil
    }

    var availableActions: [ConvertActionKind] {
        guard !staged.isEmpty else { return [] }
        let imgs = staged.filter(Self.isImage)
        let vids = staged.filter(Self.isVideo)
        let pdfs = staged.filter { $0.pathExtension.lowercased() == "pdf" }

        var list: [ConvertActionKind] = []
        if !imgs.isEmpty {
            list.append(.imagesToPDF)
            list.append(.toJPG)
            list.append(.compactJPG)
            list.append(.toPNG)
        }
        if !vids.isEmpty {
            list.append(.compressVideo)
            list.append(.extractAudio)
        }
        if !pdfs.isEmpty {
            list.append(.pdfToPNG)
        }
        list.append(.zipArchive)
        return list
    }

    func run(_ action: ConvertActionKind) {
        guard !staged.isEmpty, !busy else { return }
        let inputURLs = staged
        let inputBytes = inputURLs.reduce(Int64(0)) { $0 + Self.fileSize($1) }
        let outMode = P.convertOutput

        busy = true
        progress = 0.05
        activeLabel = action.title
        error = nil
        outputs = []
        summary = ""
        haptic(.alignment)

        currentTask = Task {
            do {
                let produced = try await Self.perform(action, on: inputURLs, outputMode: outMode) { p in
                    Task { @MainActor in ConvertModel.shared.progress = p }
                }
                guard !Task.isCancelled else { return }
                let outBytes = produced.reduce(Int64(0)) { $0 + Self.fileSize($1) }
                self.busy = false
                self.progress = 1
                self.outputs = produced
                self.summary = Self.formatSummary(inBytes: inputBytes, outBytes: outBytes, count: produced.count)
                haptic(.levelChange)
                IslandModel.shared.noteAttention(.convert, seconds: 120)
                LiveCenter.shared.post(
                    title: "Conversion complete",
                    detail: "\(produced.count == 1 ? produced[0].lastPathComponent : "\(produced.count) files") · \(self.summary)",
                    kind: "focus",
                    notify: false
                )
            } catch is CancellationError {
                self.busy = false
            } catch {
                self.busy = false
                self.error = error.localizedDescription
                haptic(.generic)
            }
        }
    }

    // MARK: - Classification & Paths

    nonisolated static func isImage(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    nonisolated static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    nonisolated private static func outputDirectory(for first: URL, mode: String) -> URL {
        let fm = FileManager.default
        switch mode {
        case "downloads":
            return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? first.deletingLastPathComponent()
        case "desktop":
            return fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? first.deletingLastPathComponent()
        default:
            if DroppedFiles.isOurs(first) || DroppedFiles.isTemporary(first) {
                return fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? first.deletingLastPathComponent()
            }
            return first.deletingLastPathComponent()
        }
    }

    nonisolated private static func uniqueURL(in dir: URL, base: String, ext: String) -> URL {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var n = 1
        while true {
            let name = n == 1 ? "\(base).\(ext)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    nonisolated private static func formatSummary(inBytes: Int64, outBytes: Int64, count: Int) -> String {
        let outStr = ByteCountFormatter.string(fromByteCount: outBytes, countStyle: .file)
        if inBytes > 0 && outBytes > 0 && outBytes < inBytes {
            let saved = Int(((Double(inBytes - outBytes) / Double(inBytes)) * 100).rounded())
            if saved >= 5 {
                let inStr = ByteCountFormatter.string(fromByteCount: inBytes, countStyle: .file)
                return "\(inStr) → \(outStr) (\(saved)% smaller)"
            }
        }
        return count == 1 ? outStr : "\(count) files · \(outStr)"
    }

    // MARK: - Native Converters

    nonisolated private static func perform(
        _ action: ConvertActionKind,
        on urls: [URL],
        outputMode: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [URL] {
        guard let first = urls.first else { throw ConvertError.message("No files selected.") }
        let outDir = outputDirectory(for: first, mode: outputMode)

        switch action {
        case .toJPG, .toPNG, .compactJPG:
            let imgs = urls.filter(isImage)
            guard !imgs.isEmpty else { throw ConvertError.message("No image files found.") }
            var results: [URL] = []
            for (i, src) in imgs.enumerated() {
                try Task.checkCancellation()
                let ext = action == .toPNG ? "png" : "jpg"
                let uti = action == .toPNG ? UTType.png.identifier : UTType.jpeg.identifier
                let base = src.deletingPathExtension().lastPathComponent + (action == .compactJPG ? "-compact" : "")
                let dest = uniqueURL(in: outDir, base: base, ext: ext)
                try convertImage(src, to: dest, uti: uti, maxDimension: action == .compactJPG ? 1280 : nil, quality: action == .compactJPG ? 0.78 : 0.88)
                results.append(dest)
                progress(Double(i + 1) / Double(imgs.count))
            }
            return results

        case .imagesToPDF:
            let imgs = urls.filter(isImage)
            guard !imgs.isEmpty else { throw ConvertError.message("No image files found.") }
            let doc = PDFDocument()
            for (i, src) in imgs.enumerated() {
                try Task.checkCancellation()
                guard let image = NSImage(contentsOf: src), let page = PDFPage(image: image) else { continue }
                doc.insert(page, at: doc.pageCount)
                progress(Double(i + 1) / Double(imgs.count))
            }
            guard doc.pageCount > 0 else { throw ConvertError.message("Couldn't read those images.") }
            let base = imgs.count == 1 ? imgs[0].deletingPathExtension().lastPathComponent : "Combined Photos"
            let dest = uniqueURL(in: outDir, base: base, ext: "pdf")
            guard doc.write(to: dest) else { throw ConvertError.message("Couldn't save PDF.") }
            return [dest]

        case .pdfToPNG:
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            guard !pdfs.isEmpty else { throw ConvertError.message("No PDF files found.") }
            var results: [URL] = []
            for pdfURL in pdfs {
                guard let doc = PDFDocument(url: pdfURL), doc.pageCount > 0 else { continue }
                let total = min(doc.pageCount, 40)
                let base = pdfURL.deletingPathExtension().lastPathComponent
                for idx in 0..<total {
                    try Task.checkCancellation()
                    guard let page = doc.page(at: idx) else { continue }
                    let bounds = page.bounds(for: .mediaBox)
                    let target = NSSize(width: max(1, bounds.width * 2), height: max(1, bounds.height * 2))
                    let img = page.thumbnail(of: target, for: .mediaBox)
                    guard let tiff = img.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) else { continue }
                    let dest = uniqueURL(in: outDir, base: "\(base)-page-\(idx + 1)", ext: "png")
                    try png.write(to: dest)
                    results.append(dest)
                    progress(Double(idx + 1) / Double(total))
                }
            }
            guard !results.isEmpty else { throw ConvertError.message("Couldn't render PDF pages.") }
            return results

        case .compressVideo, .extractAudio:
            let vids = urls.filter(isVideo)
            guard !vids.isEmpty else { throw ConvertError.message("No video files found.") }
            var results: [URL] = []
            for (i, src) in vids.enumerated() {
                try Task.checkCancellation()
                let isAudio = action == .extractAudio
                let dest = uniqueURL(
                    in: outDir,
                    base: src.deletingPathExtension().lastPathComponent + (isAudio ? "-audio" : "-compact"),
                    ext: isAudio ? "m4a" : "mp4"
                )
                try await exportMedia(src: src, dest: dest, audioOnly: isAudio) { frac in
                    progress((Double(i) + frac) / Double(vids.count))
                }
                results.append(dest)
            }
            return results

        case .zipArchive:
            let base = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archive"
            let dest = uniqueURL(in: outDir, base: base, ext: "zip")
            try await zipItems(urls, to: dest)
            progress(1)
            return [dest]
        }
    }

    nonisolated private static func convertImage(_ src: URL, to dest: URL, uti: String, maxDimension: Int?, quality: Double) throws {
        guard let source = CGImageSourceCreateWithURL(src as CFURL, nil) else {
            throw ConvertError.message("Couldn't open \(src.lastPathComponent).")
        }
        let cg: CGImage
        if let maxDimension {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            ]
            guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else {
                throw ConvertError.message("Couldn't resize \(src.lastPathComponent).")
            }
            cg = thumb
        } else {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let full = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw ConvertError.message("Couldn't decode \(src.lastPathComponent).")
            }
            cg = full
        }

        guard let destination = CGImageDestinationCreateWithURL(dest as CFURL, uti as CFString, 1, nil) else {
            throw ConvertError.message("Couldn't create \(dest.lastPathComponent).")
        }
        var props: [CFString: Any] = [:]
        if uti == UTType.jpeg.identifier {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(destination, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConvertError.message("Failed writing \(dest.lastPathComponent).")
        }
    }

    nonisolated private static func exportMedia(src: URL, dest: URL, audioOnly: Bool, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: src)
        let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetMediumQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConvertError.message("Couldn't prepare media exporter for \(src.lastPathComponent).")
        }
        session.outputURL = dest
        session.outputFileType = audioOnly ? .m4a : .mp4
        session.shouldOptimizeForNetworkUse = true

        nonisolated(unsafe) let exportSession = session
        let watcher = Task {
            while !Task.isCancelled {
                onProgress(Double(exportSession.progress))
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        defer { watcher.cancel() }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously {
                cont.resume()
            }
        }
        switch exportSession.status {
        case .completed:
            onProgress(1)
        case .cancelled:
            throw CancellationError()
        default:
            throw ConvertError.message(exportSession.error?.localizedDescription ?? "Video export failed.")
        }
    }

    nonisolated private static func zipItems(_ urls: [URL], to dest: URL) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                if urls.count == 1 {
                    p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", urls[0].path, dest.path]
                } else {
                    let stage = FileManager.default.temporaryDirectory.appendingPathComponent("notchflow-zip-\(UUID().uuidString)")
                    do {
                        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                        for u in urls {
                            let link = stage.appendingPathComponent(u.lastPathComponent)
                            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: u)
                        }
                        p.arguments = ["-c", "-k", "--sequesterRsrc", stage.path, dest.path]
                        try p.run()
                        p.waitUntilExit()
                        try? FileManager.default.removeItem(at: stage)
                        if p.terminationStatus == 0 { cont.resume() }
                        else { cont.resume(throwing: ConvertError.message("Zip failed.")) }
                        return
                    } catch {
                        try? FileManager.default.removeItem(at: stage)
                        cont.resume(throwing: error)
                        return
                    }
                }
                do {
                    try p.run()
                    p.waitUntilExit()
                    if p.terminationStatus == 0 { cont.resume() }
                    else { cont.resume(throwing: ConvertError.message("Zip failed.")) }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

enum ConvertError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let m) = self { return m }
        return nil
    }
}

// MARK: - Convert Card View

struct ConvertCard: View {
    var body: some View {
        let m = ConvertModel.shared
        if m.busy {
            HStack(spacing: Space.l) {
                ProgressRing(progress: m.progress, tint: Color(red: 0.72, green: 0.54, blue: 1.0), lineWidth: 5)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.activeLabel + "…").font(.system(size: 14, weight: .semibold))
                    Text("\(Int((m.progress * 100).rounded()))% · working locally on your Mac")
                        .font(.system(size: 12)).foregroundStyle(Ink.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") { m.clear() }.buttonStyle(ChipButtonStyle())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !m.outputs.isEmpty {
            VStack(spacing: Space.s) {
                HStack(spacing: Space.m) {
                    if let first = m.outputs.first { FileIcon(url: first, size: 38) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.outputs.count == 1 ? m.outputs[0].lastPathComponent : "\(m.outputs.count) converted files")
                            .font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text(m.summary).font(.system(size: 11.5)).foregroundStyle(Ink.focus)
                    }
                    Spacer(minLength: 4)
                    Button { m.clear() } label: { Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 24, filled: true))
                }
                HStack(spacing: 6) {
                    Button { NSWorkspace.shared.activateFileViewerSelecting(m.outputs) } label: {
                        Label("Finder", systemImage: "folder")
                    }
                    .buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.focus))

                    Button {
                        for u in m.outputs where !Activities.shared.files.contains(u) { Activities.shared.files.append(u) }
                        IslandModel.shared.select(.shelf)
                    } label: {
                        Label("Shelf", systemImage: "tray.and.arrow.down")
                    }
                    .buttonStyle(ChipButtonStyle())

                    if P.drop {
                        Button {
                            DropModel.shared.stage(m.outputs)
                            IslandModel.shared.select(.drop)
                        } label: {
                            Label("Drop", systemImage: "paperplane.fill")
                        }
                        .buttonStyle(ChipButtonStyle(tinted: Ink.drop))
                    }
                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        } else if m.staged.isEmpty {
            EmptyCard(
                symbol: "wand.and.stars",
                title: "Drop files to convert",
                detail: "Photos → PDF, HEIC → JPG, compress video for WhatsApp, extract audio, or zip."
            )
        } else {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.m) {
                    if let first = m.staged.first { FileIcon(url: first, size: 32) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(m.staged.count == 1 ? m.staged[0].lastPathComponent : "\(m.staged.count) files ready to convert")
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text(m.error ?? "Pick a local conversion — nothing leaves your Mac.")
                            .font(.system(size: 11)).foregroundStyle(m.error == nil ? Ink.tertiary : Ink.alarm).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { m.clear() } label: { Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold)) }
                        .buttonStyle(IconButtonStyle(size: 24, filled: true))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(m.availableActions) { act in
                            Button { m.run(act) } label: {
                                Label(act.title, systemImage: act.symbol)
                            }
                            .buttonStyle(ChipButtonStyle(tinted: act.tint))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}
