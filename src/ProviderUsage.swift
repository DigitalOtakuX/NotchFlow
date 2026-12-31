// Multi-provider AI Status, Live Remaining Quotas & Persistent Web Account Sync
// (Gemini/Antigravity, Claude, ChatGPT/Codex, Ollama).
//
// Sources (100% documented & user-authorized):
//   • Antigravity / Gemini — official `agy usage --json` (5h & weekly remaining % + reset time for
//                            both Gemini Models and Claude/GPT models) + optional Gemini API counter
//   • Claude               — persistent signed-in `claude.ai/settings/usage` sync + Antigravity 3P
//                            Claude quota + local ~/.claude/projects 5h session estimate
//   • ChatGPT / Codex      — persistent signed-in `chatgpt.com` usage sync + OpenAI API rate-limit
//                            headers + Antigravity 3P GPT quota + local ~/.codex/sessions
//   • Ollama               — live loaded models & VRAM from http://127.0.0.1:11434/api/ps

import AppKit
import Observation
import SwiftUI
import WebKit

enum AIProviderID: String, CaseIterable, Identifiable {
    case gemini, claude, chatgpt, ollama
    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemini: return "Gemini"
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .ollama: return "Ollama"
        }
    }

    var symbol: String {
        switch self {
        case .gemini: return "sparkles"
        case .claude: return "sparkle"
        case .chatgpt: return "bubble.left.and.sparkles.fill"
        case .ollama: return "desktopcomputer"
        }
    }

    var tint: Color {
        switch self {
        case .gemini: return Color(red: 0.44, green: 0.72, blue: 1.0)
        case .claude: return Color(red: 0.96, green: 0.60, blue: 0.36)
        case .chatgpt: return Color(red: 0.30, green: 0.84, blue: 0.64)
        case .ollama: return Color(red: 0.74, green: 0.64, blue: 1.0)
        }
    }

    var usageURL: URL? {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")
        case .gemini: return URL(string: "https://aistudio.google.com/usage")
        case .chatgpt: return URL(string: "https://chatgpt.com/codex/settings/usage")
        case .ollama: return nil
        }
    }

    var appBundleIDs: [String] {
        switch self {
        case .gemini: return ["com.google.antigravity", "com.google.antigravity.ide", "com.exafunction.windsurf"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .chatgpt: return ["com.openai.chat"]
        case .ollama: return ["com.electron.ollama"]
        }
    }
}

enum ClaudePlanTier: String, CaseIterable, Identifiable {
    case pro, max5, max20
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pro: return "Claude Pro"
        case .max5: return "Claude Max (5×)"
        case .max20: return "Claude Max (20×)"
        }
    }
    var fiveHourBudget: Int {
        switch self {
        case .pro: return 1_200_000
        case .max5: return 6_000_000
        case .max20: return 24_000_000
        }
    }
}

struct ProviderSnapshot: Identifiable, Equatable {
    let id: AIProviderID
    var active: Bool
    var statusText: String
    /// Remaining capacity from 0.0 (exhausted) to 1.0 (100% left); nil when unknown.
    var remainingFraction: Double?
    /// Primary short badge, e.g. "72% left", "100% left", "Local ∞".
    var limitText: String
    /// Secondary detail / tooltip, e.g. "5h · 92% wk · resets 4h 38m".
    var detailText: String

    /// Kept for backward compatibility with existing tests/callers (fraction used: 0...1).
    var limitFraction: Double? {
        remainingFraction.map { max(0, min(1, 1.0 - $0)) }
    }
}

/// Persisted quota parsed from an official `agy usage --json` call.
struct AntigravityQuotaBucket: Codable, Equatable, Sendable {
    var id: String
    var window: String              // "5h" or "weekly"
    var remainingFraction: Double   // 0...1
    var resetTime: Date?
    var description: String
}

struct AntigravityQuota: Codable, Equatable, Sendable {
    var gemini5h: AntigravityQuotaBucket?
    var geminiWeekly: AntigravityQuotaBucket?
    var thirdParty5h: AntigravityQuotaBucket?
    var thirdPartyWeekly: AntigravityQuotaBucket?
    var fetchedAt: Date
}

/// Persisted usage reading synced from the user's open signed-in usage page inside `ProviderAccountWindow`.
struct WebSyncedUsage: Codable, Equatable, Sendable {
    var remainingFraction: Double   // 0...1 left
    var weeklyRemaining: Double?    // optional weekly 0...1 left
    var resetNote: String           // e.g. "2h 15m"
    var sourceLabel: String         // e.g. "claude.ai"
    var syncedAt: Date
}

extension P {
    static var claudePlan: ClaudePlanTier {
        ClaudePlanTier(rawValue: defaults.string(forKey: "usage.claudePlan") ?? "") ?? .pro
    }
    static var geminiDailyLimit: Int {
        let v = defaults.integer(forKey: "usage.geminiDailyLimit")
        return v > 0 ? v : 250
    }
    static var ollamaURL: String {
        defaults.string(forKey: "ai.ollamaURL") ?? "http://127.0.0.1:11434"
    }
}

@MainActor @Observable
final class ProviderUsageMonitor {
    static let shared = ProviderUsageMonitor()

    var snapshots: [ProviderSnapshot] = [
        ProviderSnapshot(id: .gemini, active: false, statusText: "Scanning…", remainingFraction: nil, limitText: "Checking…", detailText: "Antigravity & Gemini"),
        ProviderSnapshot(id: .claude, active: false, statusText: "Scanning…", remainingFraction: nil, limitText: "Checking…", detailText: "Claude"),
        ProviderSnapshot(id: .chatgpt, active: false, statusText: "Scanning…", remainingFraction: nil, limitText: "Checking…", detailText: "ChatGPT / Codex"),
        ProviderSnapshot(id: .ollama, active: false, statusText: "Scanning…", remainingFraction: 1.0, limitText: "Local ∞", detailText: "Offline models"),
    ]
    var scanning = false
    var lastScan: Date?
    var agyQuota: AntigravityQuota?
    var webSynced: [AIProviderID: WebSyncedUsage] = [:]

    private var geminiTodayCount: Int {
        get { resetGeminiIfNewDay(); return P.defaults.integer(forKey: "usage.geminiTodayCount") }
        set { resetGeminiIfNewDay(); P.set(newValue, "usage.geminiTodayCount") }
    }
    private var geminiTodayTokens: Int {
        get { resetGeminiIfNewDay(); return P.defaults.integer(forKey: "usage.geminiTodayTokens") }
        set { resetGeminiIfNewDay(); P.set(newValue, "usage.geminiTodayTokens") }
    }

    @ObservationIgnored private var openAIHeaderCache: (remainingReq: Int, limitReq: Int, checked: Date)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var lastOllamaModel: String?
    @ObservationIgnored private var lastOllamaStarted: Date?

    private init() {
        loadPersistedSyncs()
    }

    func recordGeminiUsage(tokens: Int) {
        geminiTodayCount += 1
        geminiTodayTokens += max(0, tokens)
        scanNow()
    }

    func recordOpenAIRateLimit(remaining: Int, limit: Int) {
        guard limit > 0 else { return }
        openAIHeaderCache = (remaining, limit, Date())
        scanNow()
    }

    func saveWebSync(_ usage: WebSyncedUsage, for provider: AIProviderID) {
        webSynced[provider] = usage
        if let data = try? JSONEncoder().encode(usage) {
            P.defaults.set(data, forKey: "usage.webSync.\(provider.rawValue)")
        }
        scanNow()
    }

    func clearWebSync(for provider: AIProviderID) {
        webSynced.removeValue(forKey: provider)
        P.defaults.removeObject(forKey: "usage.webSync.\(provider.rawValue)")
        scanNow()
    }

    private func loadPersistedSyncs() {
        let dec = JSONDecoder()
        for p in AIProviderID.allCases {
            if let data = P.defaults.data(forKey: "usage.webSync.\(p.rawValue)"),
               let val = try? dec.decode(WebSyncedUsage.self, from: data),
               Date().timeIntervalSince(val.syncedAt) < 7 * 86_400 {
                webSynced[p] = val
            }
        }
        if let data = P.defaults.data(forKey: "usage.agyQuotaCache"),
           let q = try? dec.decode(AntigravityQuota.self, from: data),
           Date().timeIntervalSince(q.fetchedAt) < 12 * 3600 {
            agyQuota = q
        }
    }

    private func persistAgyQuota(_ q: AntigravityQuota) {
        agyQuota = q
        if let data = try? JSONEncoder().encode(q) {
            P.defaults.set(data, forKey: "usage.agyQuotaCache")
        }
    }

    private func resetGeminiIfNewDay() {
        let today = Self.dayKey()
        if P.defaults.string(forKey: "usage.geminiDay") != today {
            P.set(today, "usage.geminiDay")
            P.set(0, "usage.geminiTodayCount")
            P.set(0, "usage.geminiTodayTokens")
        }
    }

    private static func dayKey() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    /// Scans all 4 providers (Gemini/Antigravity, Claude, ChatGPT, Ollama) immediately.
    /// Pass `forceQuota: true` to bypass the 60s cache on `agy usage --json`.
    func scanNow(forceQuota: Bool = false) {
        scanTask?.cancel()
        scanning = true

        let runningApps = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        let allRunning = AgentMonitor.shared.allRunningTasks
        let pendingApprovals = AgentMonitor.shared.pendingApprovals.count
        let claudePlan = P.claudePlan
        let ollamaBase = P.ollamaURL
        let existingAgy = agyQuota
        let syncedMap = webSynced

        scanTask = Task {
            async let agyTask: AntigravityQuota? = {
                if !forceQuota, let cached = existingAgy, Date().timeIntervalSince(cached.fetchedAt) < 60 {
                    return cached
                }
                return await Self.fetchAntigravityQuota() ?? existingAgy
            }()
            async let claudeUsage = Self.scanClaudeLocalUsage()
            async let codexUsage = Self.scanCodexLocalUsage()
            async let ollamaState = Self.scanOllama(baseURL: ollamaBase)

            let (agy, cUsage, cxUsage, oState) = await (agyTask, claudeUsage, codexUsage, ollamaState)
            guard !Task.isCancelled else { return }

            if let agy, agy != existingAgy {
                self.persistAgyQuota(agy)
            }

            // Track Ollama live model start/finish for the interactive task queue.
            self.reconcileOllamaTask(oState)

            // 1. Gemini / Antigravity snapshot
            let agWorking = allRunning.contains { $0.kind == .antigravity || $0.kind == .gemini }
            let agAppOpen = runningApps.contains(where: { $0.contains("antigravity") })
            let geminiActive = agWorking
            let geminiStatus: String = {
                if agWorking { return "Working" }
                if agAppOpen { return "Antigravity" }
                return "Ready"
            }()

            let geminiRem: Double?
            let geminiLimitLabel: String
            let geminiDetail: String
            if let b5 = agy?.gemini5h ?? agy?.geminiWeekly {
                let rem = max(0, min(1, b5.remainingFraction))
                geminiRem = rem
                geminiLimitLabel = "\(Int((rem * 100).rounded()))% left"
                var parts: [String] = []
                if let f5 = agy?.gemini5h {
                    var s = "5h: \(Int((f5.remainingFraction * 100).rounded()))% left"
                    if let rt = f5.resetTime { s += " (\(Self.shortCountdown(rt)))" }
                    parts.append(s)
                }
                if let wk = agy?.geminiWeekly {
                    parts.append("Wk: \(Int((wk.remainingFraction * 100).rounded()))%")
                }
                geminiDetail = parts.joined(separator: " · ")
            } else if let web = syncedMap[.gemini] {
                geminiRem = web.remainingFraction
                geminiLimitLabel = "\(Int((web.remainingFraction * 100).rounded()))% left"
                geminiDetail = "Synced \(Self.shortAgo(web.syncedAt))"
            } else {
                geminiRem = nil
                geminiLimitLabel = "Tap to sync"
                geminiDetail = "Antigravity / Gemini"
            }

            let geminiSnap = ProviderSnapshot(
                id: .gemini,
                active: geminiActive,
                statusText: geminiStatus,
                remainingFraction: geminiRem,
                limitText: geminiLimitLabel,
                detailText: geminiDetail
            )

            // 2. Claude snapshot
            let claudeAppRunning = runningApps.contains("com.anthropic.claudefordesktop")
            let claudeWorking = allRunning.contains { $0.kind == .claude }
            let claudeActive = pendingApprovals > 0 || claudeWorking
            let claudeStatus: String = {
                if pendingApprovals > 0 { return "Approval!" }
                if claudeWorking { return "Working" }
                if claudeAppRunning { return "App open" }
                return "Idle"
            }()

            let claudeRem: Double?
            let claudeLimitLabel: String
            let claudeDetail: String
            if let web = syncedMap[.claude], Date().timeIntervalSince(web.syncedAt) < 6 * 3600 {
                claudeRem = web.remainingFraction
                claudeLimitLabel = "\(Int((web.remainingFraction * 100).rounded()))% left"
                var d = "claude.ai"
                if let wk = web.weeklyRemaining { d += " · Wk \(Int((wk * 100).rounded()))%" }
                if !web.resetNote.isEmpty { d += " · \(web.resetNote)" }
                claudeDetail = d
            } else if cUsage.fiveHourTokens > 0 {
                let used = min(1.0, Double(cUsage.fiveHourTokens) / Double(max(1, claudePlan.fiveHourBudget)))
                claudeRem = max(0, 1.0 - used)
                claudeLimitLabel = "\(Int(((1.0 - used) * 100).rounded()))% left"
                claudeDetail = "\(Self.shortTokens(cUsage.fiveHourTokens)) / 5h · \(claudePlan.title)"
            } else if let tp = agy?.thirdParty5h ?? agy?.thirdPartyWeekly {
                let rem = max(0, min(1, tp.remainingFraction))
                claudeRem = rem
                claudeLimitLabel = "\(Int((rem * 100).rounded()))% left"
                var parts = ["AGY 5h: \(Int((rem * 100).rounded()))%"]
                if let wk = agy?.thirdPartyWeekly {
                    parts.append("Wk: \(Int((wk.remainingFraction * 100).rounded()))%")
                }
                claudeDetail = parts.joined(separator: " · ") + " · Tap for claude.ai"
            } else {
                claudeRem = nil
                claudeLimitLabel = "Sign in"
                claudeDetail = "Tap to sync claude.ai limits"
            }

            let claudeSnap = ProviderSnapshot(
                id: .claude,
                active: claudeActive,
                statusText: claudeStatus,
                remainingFraction: claudeRem,
                limitText: claudeLimitLabel,
                detailText: claudeDetail
            )

            // 3. ChatGPT / OpenAI / Codex snapshot
            let chatgptApp = runningApps.contains("com.openai.chat")
            let codexWorking = allRunning.contains { $0.kind == .codex }
            let chatgptActive = codexWorking
            let chatgptStatus: String = {
                if codexWorking { return "Codex live" }
                if chatgptApp { return "App open" }
                return "Idle"
            }()

            let chatgptRem: Double?
            let chatgptLimitLabel: String
            let chatgptDetail: String
            if let web = syncedMap[.chatgpt], Date().timeIntervalSince(web.syncedAt) < 6 * 3600 {
                chatgptRem = web.remainingFraction
                chatgptLimitLabel = "\(Int((web.remainingFraction * 100).rounded()))% left"
                chatgptDetail = web.resetNote.isEmpty ? "chatgpt.com · \(Self.shortAgo(web.syncedAt))" : "chatgpt.com · \(web.resetNote)"
            } else if let tp = agy?.thirdParty5h ?? agy?.thirdPartyWeekly {
                let rem = max(0, min(1, tp.remainingFraction))
                chatgptRem = rem
                chatgptLimitLabel = "\(Int((rem * 100).rounded()))% left"
                chatgptDetail = "AGY 3P quota · Tap for chatgpt.com"
            } else if cxUsage.todayMessages > 0 {
                chatgptRem = nil
                chatgptLimitLabel = "\(cxUsage.todayMessages) msgs"
                chatgptDetail = "Codex today · Tap to sync"
            } else {
                chatgptRem = nil
                chatgptLimitLabel = "Sign in"
                chatgptDetail = "Tap to sync chatgpt.com limits"
            }

            let chatgptSnap = ProviderSnapshot(
                id: .chatgpt,
                active: chatgptActive,
                statusText: chatgptStatus,
                remainingFraction: chatgptRem,
                limitText: chatgptLimitLabel,
                detailText: chatgptDetail
            )

            // 4. Ollama local snapshot
            let ollamaSnap = ProviderSnapshot(
                id: .ollama,
                active: oState.running,
                statusText: oState.loadedModel ?? (oState.reachable ? "\(oState.installedCount) models" : "Offline"),
                remainingFraction: oState.reachable ? 1.0 : nil,
                limitText: oState.loadedSize ?? (oState.reachable ? "Local ∞" : "Offline"),
                detailText: oState.loadedModel.map { "Loaded: \($0)" } ?? "100% offline unlimited"
            )

            self.snapshots = [geminiSnap, claudeSnap, chatgptSnap, ollamaSnap]
            self.lastScan = Date()
            self.scanning = false
        }
    }

    private func reconcileOllamaTask(_ oState: OllamaScan) {
        if let model = oState.loadedModel {
            if lastOllamaModel != model {
                lastOllamaModel = model
                lastOllamaStarted = Date()
            }
            let elapsed = Int(Date().timeIntervalSince(lastOllamaStarted ?? Date()))
            AgentMonitor.shared.upsertManagedTask(
                id: "ollama-live",
                kind: .ollama,
                name: "Ollama · \(model)",
                detail: oState.loadedSize ?? "Model loaded in memory",
                elapsedSeconds: elapsed
            )
        } else if let prev = lastOllamaModel {
            let elapsed = Int(Date().timeIntervalSince(lastOllamaStarted ?? Date()))
            lastOllamaModel = nil
            lastOllamaStarted = nil
            AgentMonitor.shared.finishManagedTask(
                id: "ollama-live",
                kind: .ollama,
                name: "Ollama · \(prev)",
                detail: "Work done",
                notifyPeek: elapsed >= 5
            )
        }
    }

    // MARK: - Official Antigravity CLI Quota Scanner (`agy usage --json`)

    nonisolated static func findAgyBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.gemini/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/Applications/Antigravity.app/Contents/Resources/bin/agy",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static func fetchAntigravityQuota() async -> AntigravityQuota? {
        guard let bin = findAgyBinary() else { return nil }
        return await Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["usage", "--json"]
            let outPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
            } catch {
                return nil
            }
            // Safety timeout (12s) so a slow network never hangs the background task.
            let deadline = Date().addingTimeInterval(12)
            while p.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(80))
            }
            if p.isRunning {
                p.terminate()
                return nil
            }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            return parseAntigravityQuotaJSON(data)
        }.value
    }

    /// Parses the official `agy usage --json` stdout payload into structured remaining-quota buckets.
    nonisolated static func parseAntigravityQuotaJSON(_ data: Data, now: Date = Date()) -> AntigravityQuota? {
        // Strip any spinner/ANSI prefix before the first '{'
        let raw = String(decoding: data, as: UTF8.self)
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}"),
              start <= end else { return nil }
        let jsonData = Data(raw[start...end].utf8)
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let cmd = root["command"] as? [String: Any],
              let payload = cmd["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()

        var quota = AntigravityQuota(fetchedAt: now)
        for group in groups {
            let gName = (group["name"] as? String ?? "").lowercased()
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            for b in buckets {
                let id = b["id"] as? String ?? ""
                let window = (b["window"] as? String ?? "").lowercased()
                guard let rem = (b["remaining_fraction"] as? NSNumber)?.doubleValue else { continue }
                let resetStr = b["reset_time"] as? String ?? ""
                let resetDate = resetStr.isEmpty ? nil : (isoFrac.date(from: resetStr) ?? isoPlain.date(from: resetStr))
                let desc = b["description"] as? String ?? ""
                let parsed = AntigravityQuotaBucket(
                    id: id,
                    window: window,
                    remainingFraction: max(0, min(1, rem)),
                    resetTime: resetDate,
                    description: desc
                )
                if gName.contains("gemini") || id.hasPrefix("gemini") {
                    if window == "5h" || id.contains("5h") { quota.gemini5h = parsed }
                    else if window == "weekly" || id.contains("week") { quota.geminiWeekly = parsed }
                } else if gName.contains("claude") || gName.contains("gpt") || id.hasPrefix("3p") {
                    if window == "5h" || id.contains("5h") { quota.thirdParty5h = parsed }
                    else if window == "weekly" || id.contains("week") { quota.thirdPartyWeekly = parsed }
                }
            }
        }
        guard quota.gemini5h != nil || quota.geminiWeekly != nil || quota.thirdParty5h != nil || quota.thirdPartyWeekly != nil else {
            return nil
        }
        return quota
    }

    // MARK: - Visible Usage Text Parser (for user's open signed-in claude.ai / chatgpt.com pages)

    /// Parses rendered visible usage text from an open official usage page (e.g. claude.ai/settings/usage).
    nonisolated static func parseVisibleUsageText(_ text: String, provider: AIProviderID, now: Date = Date()) -> WebSyncedUsage? {
        let cleaned = text.replacingOccurrences(of: "\r", with: "\n")
        let lines = cleaned.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }

        // Look for explicit "X% remaining" / "X% left" OR "X% used" patterns near session/weekly headers.
        func matchPercent(_ s: String) -> (pct: Double, isUsed: Bool)? {
            let low = s.lowercased()
            let ns = low as NSString
            if let rx = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%\s*(used|consumed)"#),
               let m = rx.firstMatch(in: low, range: NSRange(location: 0, length: ns.length)),
               let v = Double(ns.substring(with: m.range(at: 1))), v >= 0, v <= 100 {
                return (v, true)
            }
            if let rx = try? NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)\s*%\s*(remaining|left|available)"#),
               let m = rx.firstMatch(in: low, range: NSRange(location: 0, length: ns.length)),
               let v = Double(ns.substring(with: m.range(at: 1))), v >= 0, v <= 100 {
                return (v, false)
            }
            return nil
        }

        var sessionRem: Double?
        var weeklyRem: Double?
        var resetNote = ""
        var context: String = ""

        var skipNext = false
        for (idx, line) in lines.enumerated() {
            if skipNext { skipNext = false; continue }
            let low = line.lowercased()
            if low.contains("current session") || low.contains("5-hour") || low.contains("5 hour") || low.contains("session limit") {
                context = "session"
            } else if low.contains("weekly") || low.contains("7-day") || low.contains("all models") {
                context = "weekly"
            }
            if resetNote.isEmpty, low.contains("resets in ") || low.contains("resets ") {
                if let range = low.range(of: "resets in ") {
                    resetNote = "resets " + String(line[range.upperBound...]).prefix(20)
                } else if let range = low.range(of: "resets ") {
                    resetNote = "resets " + String(line[range.upperBound...]).prefix(20)
                }
            }
            var hit = matchPercent(line)
            if hit == nil, idx + 1 < lines.count, line.hasSuffix("%") {
                if let paired = matchPercent("\(line) \(lines[idx + 1])") {
                    hit = paired
                    skipNext = true
                }
            }
            if let hit {
                let rem = max(0, min(1, hit.isUsed ? (100.0 - hit.pct) / 100.0 : hit.pct / 100.0))
                if context == "weekly" {
                    if weeklyRem == nil { weeklyRem = rem }
                } else if sessionRem == nil {
                    sessionRem = rem
                } else if weeklyRem == nil {
                    weeklyRem = rem
                }
            }
        }

        guard let primary = sessionRem ?? weeklyRem else { return nil }
        let host = provider == .claude ? "claude.ai" : (provider == .chatgpt ? "chatgpt.com" : "aistudio")
        return WebSyncedUsage(
            remainingFraction: primary,
            weeklyRemaining: sessionRem != nil ? weeklyRem : nil,
            resetNote: resetNote.trimmingCharacters(in: .whitespaces),
            sourceLabel: host,
            syncedAt: now
        )
    }

    // MARK: - Local Scanners (Claude Code, Codex, Ollama, OpenAI API)

    struct LocalTokenUsage: Sendable {
        var fiveHourTokens: Int = 0
        var todayMessages: Int = 0
    }

    nonisolated static func scanClaudeLocalUsage() async -> LocalTokenUsage {
        await Task.detached(priority: .utility) {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
            return scanJSONLFolder(root)
        }.value
    }

    nonisolated static func scanCodexLocalUsage() async -> LocalTokenUsage {
        await Task.detached(priority: .utility) {
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")
            return scanJSONLFolder(root)
        }.value
    }

    nonisolated private static func scanJSONLFolder(_ root: URL) -> LocalTokenUsage {
        var result = LocalTokenUsage()
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else {
            return result
        }
        let now = Date()
        let dayAgo = now.addingTimeInterval(-24 * 3600)
        let fiveHoursAgo = now.addingTimeInterval(-5 * 3600)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()

        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            let vals = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
            if let mod = vals?.contentModificationDate, mod < dayAgo { continue }
            guard let data = try? Data(contentsOf: fileURL),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                guard line.contains("\"usage\""),
                      let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                let tsStr = obj["timestamp"] as? String ?? ""
                let date = iso.date(from: tsStr) ?? isoPlain.date(from: tsStr) ?? now
                guard date >= dayAgo else { continue }
                result.todayMessages += 1
                if date >= fiveHoursAgo,
                   let msg = obj["message"] as? [String: Any],
                   let usage = msg["usage"] as? [String: Any] {
                    let inp = usage["input_tokens"] as? Int ?? 0
                    let out = usage["output_tokens"] as? Int ?? 0
                    let cacheCreate = usage["cache_creation_input_tokens"] as? Int ?? 0
                    let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
                    result.fiveHourTokens += inp + out * 4 + cacheCreate + cacheRead / 10
                }
            }
        }
        return result
    }

    struct OllamaScan: Sendable {
        var reachable = false
        var running = false
        var loadedModel: String?
        var loadedSize: String?
        var installedCount = 0
    }

    nonisolated static func scanOllama(baseURL: String) async -> OllamaScan {
        var out = OllamaScan()
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let psURL = URL(string: "\(base)/api/ps"), let tagsURL = URL(string: "\(base)/api/tags") else { return out }

        var psReq = URLRequest(url: psURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.8)
        psReq.httpMethod = "GET"
        if let (data, resp) = try? await URLSession.shared.data(for: psReq),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            out.reachable = true
            if let models = obj["models"] as? [[String: Any]], let first = models.first {
                out.running = true
                out.loadedModel = first["name"] as? String
                if let bytes = first["size"] as? Int64 {
                    out.loadedSize = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
                }
            }
        }

        var tagsReq = URLRequest(url: tagsURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1.8)
        tagsReq.httpMethod = "GET"
        if let (data, resp) = try? await URLSession.shared.data(for: tagsReq),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let models = obj["models"] as? [[String: Any]] {
            out.reachable = true
            out.installedCount = models.count
        }
        return out
    }

    nonisolated static func checkOpenAILimitsIfNeeded(apiKey: String, cached: (remainingReq: Int, limitReq: Int, checked: Date)?) async -> (remaining: Int, limit: Int)? {
        guard !apiKey.isEmpty else { return nil }
        if let cached, Date().timeIntervalSince(cached.checked) < 60 {
            return (cached.remainingReq, cached.limitReq)
        }
        guard let url = URL(string: "https://api.openai.com/v1/models") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        req.httpMethod = "GET"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        let remStr = http.value(forHTTPHeaderField: "x-ratelimit-remaining-requests")
        let limStr = http.value(forHTTPHeaderField: "x-ratelimit-limit-requests")
        if let r = remStr.flatMap(Int.init), let l = limStr.flatMap(Int.init), l > 0 {
            return (r, l)
        }
        return nil
    }

    nonisolated static func shortTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1_000)k" }
        return "\(n)"
    }

    nonisolated static func shortCountdown(_ target: Date, now: Date = Date()) -> String {
        let s = Int(target.timeIntervalSince(now))
        if s <= 60 { return "soon" }
        let d = s / 86_400
        let h = (s % 86_400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }

    nonisolated static func shortAgo(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60)m ago" }
        if s < 86_400 { return "\(s / 3600)h ago" }
        return "\(s / 86_400)d ago"
    }
}

// MARK: - Persistent Official Account & Usage Window (Per-Provider WebViews + OAuth Popups + Sync to Notch)

@MainActor
final class ProviderAccountWindow {
    static let shared = ProviderAccountWindow()

    private var window: NSWindow?
    private let state = AccountSheetState()

    func show(_ provider: AIProviderID) {
        let target = provider == .ollama ? .claude : provider
        state.select(target)
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 960, height: 660),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            w.title = "AI Accounts & Usage Sync"
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.contentView = NSHostingView(rootView: ProviderAccountSheetView(state: state))
            w.center()
            w.isReleasedWhenClosed = false
            w.setFrameAutosaveName("NotchFlowAIAccounts")
            window = w
        }
        IslandController.shared?.collapse()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor @Observable
private final class AccountSheetState {
    var selected: AIProviderID = .claude
    var loading = false
    var statusBanner = ""
    var isOnLoginPage = false
    @ObservationIgnored var webViews: [AIProviderID: WKWebView] = [:]

    func select(_ provider: AIProviderID) {
        selected = provider
        statusBanner = ""
        updateLoginFlag()
    }

    func activeWebView() -> WKWebView? { webViews[selected] }

    func reload() {
        activeWebView()?.reload()
    }

    func goToUsagePage() {
        guard let url = selected.usageURL else { return }
        activeWebView()?.load(URLRequest(url: url))
    }

    func openExternal() {
        if let u = activeWebView()?.url ?? selected.usageURL {
            NSWorkspace.shared.open(u)
        }
    }

    func updateLoginFlag() {
        let path = (activeWebView()?.url?.absoluteString ?? "").lowercased()
        isOnLoginPage = path.contains("login") || path.contains("signin") || path.contains("auth") || path.contains("accounts.google")
    }

    func syncCurrentPageToNotch(manual: Bool = false) {
        let provider = selected
        guard let wv = webViews[provider] else { return }
        updateLoginFlag()
        wv.evaluateJavaScript("document.body ? document.body.innerText : ''") { [weak self] val, _ in
            Task { @MainActor in
                guard let self else { return }
                let text = val as? String ?? ""
                if let parsed = ProviderUsageMonitor.parseVisibleUsageText(text, provider: provider) {
                    ProviderUsageMonitor.shared.saveWebSync(parsed, for: provider)
                    let pct = Int((parsed.remainingFraction * 100).rounded())
                    self.statusBanner = "Synced \(provider.title): \(pct)% left"
                    if manual { haptic(.alignment) }
                } else if manual {
                    self.statusBanner = self.isOnLoginPage
                        ? "Sign in below first, then open your Usage page and click Sync."
                        : "No percentage found on this page yet — navigate to your Usage page, then click Sync."
                }
            }
        }
    }
}

private struct ProviderAccountSheetView: View {
    @Bindable var state: AccountSheetState
    private let webProviders: [AIProviderID] = [.claude, .chatgpt, .gemini]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    ForEach(webProviders) { p in
                        let on = state.selected == p
                        Button { state.select(p) } label: {
                            Label(p == .gemini ? "AI Studio" : p.title, systemImage: p.symbol)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(on ? .white : .secondary)
                                .padding(.horizontal, 10).frame(height: 26)
                                .background(Capsule().fill(on ? p.tint.opacity(0.28) : Color.white.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer()
                if state.loading { ProgressView().controlSize(.small) }
                Button { state.syncCurrentPageToNotch(manual: true) } label: {
                    Label("Sync to Notch", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
                .help("Read visible usage limits from this page into the notch")

                Button { state.goToUsagePage() } label: { Image(systemName: "chart.bar.fill") }
                    .buttonStyle(.bordered).controlSize(.small).help("Jump to Usage page")
                Button { state.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.bordered).controlSize(.small).help("Reload")
                Button { state.openExternal() } label: { Label("Browser", systemImage: "safari") }
                    .buttonStyle(.bordered).controlSize(.small).help("Open in default browser")
            }
            .padding(.horizontal, 14)
            .padding(.top, 34)
            .padding(.bottom, 8)
            .background(Color(white: 0.10))

            if !state.statusBanner.isEmpty || state.isOnLoginPage {
                HStack(spacing: 8) {
                    Image(systemName: state.statusBanner.hasPrefix("Synced") ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(state.statusBanner.hasPrefix("Synced") ? .green : .secondary)
                    Text(!state.statusBanner.isEmpty ? state.statusBanner : "Sign in inside this window (email code / password keeps cookies saved here) so your usage limits sync straight into the notch.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Color(white: 0.13))
            }

            Divider()

            ZStack {
                ForEach(webProviders) { p in
                    PersistentProviderWebView(provider: p, state: state)
                        .opacity(state.selected == p ? 1 : 0)
                        .allowsHitTesting(state.selected == p)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(white: 0.08))
    }
}

private struct PersistentProviderWebView: NSViewRepresentable {
    let provider: AIProviderID
    var state: AccountSheetState

    func makeCoordinator() -> Coordinator { Coordinator(provider: provider, state: state) }

    func makeNSView(context: Context) -> WKWebView {
        if let existing = state.webViews[provider] {
            return existing
        }
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.uiDelegate = context.coordinator
        wv.allowsBackForwardNavigationGestures = true
        state.webViews[provider] = wv
        if let url = provider.usageURL {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let provider: AIProviderID
        let state: AccountSheetState
        private var popups: [NSWindow] = []

        init(provider: AIProviderID, state: AccountSheetState) {
            self.provider = provider
            self.state = state
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in
                if state.selected == provider { state.loading = true }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                if state.selected == provider {
                    state.loading = false
                    state.updateLoginFlag()
                }
                // Wait briefly for SPA hydration, then automatically sync visible usage limits if present.
                try? await Task.sleep(for: .seconds(2.2))
                guard state.webViews[provider] === webView else { return }
                let val = try? await webView.evaluateJavaScript("document.body ? document.body.innerText : ''")
                let text = val as? String ?? ""
                if let parsed = ProviderUsageMonitor.parseVisibleUsageText(text, provider: self.provider) {
                    ProviderUsageMonitor.shared.saveWebSync(parsed, for: self.provider)
                    if self.state.selected == self.provider {
                        let pct = Int((parsed.remainingFraction * 100).rounded())
                        self.state.statusBanner = "Synced \(self.provider.title): \(pct)% left"
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                if state.selected == provider { state.loading = false }
            }
        }

        // Handle OAuth / SSO popups cleanly in a real window sharing the exact same cookie store.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                let popupWV = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 640), configuration: configuration)
                popupWV.uiDelegate = self
                let win = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                    styleMask: [.titled, .closable, .resizable],
                    backing: .buffered,
                    defer: false
                )
                win.title = "Sign In — \(provider.title)"
                win.contentView = popupWV
                win.center()
                win.makeKeyAndOrderFront(nil)
                popups.append(win)
                return popupWV
            }
            return nil
        }

        func webViewDidClose(_ webView: WKWebView) {
            if let win = webView.window {
                win.close()
                popups.removeAll { $0 === win }
            }
        }
    }
}
