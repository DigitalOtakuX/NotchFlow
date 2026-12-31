// Interactive AI Dock, Live Agent Process & Hook Monitor:
//   1. Loopback HTTP hook server (127.0.0.1:47392):
//      • /hook/agy        — official Antigravity global hooks (~/.gemini/config/hooks.json):
//                           live PreInvocation / PreToolUse / PostToolUse / Stop tracking & ✓ done peeks
//      • /hook/permission — interactive Claude Code Allow/Deny approvals right in the notch
//      • /hook/event      — Claude Code live task start/tool/Stop ✓ tracking
//   2. Process, Ollama & Terminal Build watcher (Claude CLI, Gemini CLI, Codex, Aider, Ollama, builds).
//   3. Interactive AI Dock card combining live remaining limits + running spinners + green ✓ done checklist.

import AppKit
import Network
import Observation
import SwiftUI

extension P {
    static var agentsEnabled: Bool { bool("agents.enabled", true) }
    static var agentClaudeHooks: Bool { bool("agents.claudeHooks", true) }
    static var agentWatchCLI: Bool { bool("agents.watchCLI", true) }
    static var agentWatchBuilds: Bool { bool("agents.watchBuilds", true) }
    static var agentBuildThreshold: Double { double("agents.buildThreshold", 10) }
    static var agentAutoExpandApproval: Bool { bool("agents.autoExpandApproval", true) }
}

enum AgentSourceKind: String, Equatable {
    case claude, antigravity, gemini, codex, aider, ollama, build, custom

    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        case .gemini: return "Gemini CLI"
        case .codex: return "Codex"
        case .aider: return "Aider"
        case .ollama: return "Ollama"
        case .build: return "Build"
        case .custom: return "Agent"
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .antigravity: return "atom"
        case .gemini: return "sparkles"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .aider: return "terminal.fill"
        case .ollama: return "desktopcomputer"
        case .build: return "hammer.fill"
        case .custom: return "cpu"
        }
    }

    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.96, green: 0.62, blue: 0.36)
        case .antigravity: return Color(red: 0.42, green: 0.72, blue: 1.0)
        case .gemini: return Color(red: 0.56, green: 0.62, blue: 1.0)
        case .codex: return Color(red: 0.36, green: 0.86, blue: 0.62)
        case .aider: return Color(red: 0.92, green: 0.76, blue: 0.32)
        case .ollama: return Color(red: 0.74, green: 0.64, blue: 1.0)
        case .build: return Color(red: 0.48, green: 0.82, blue: 0.96)
        case .custom: return Ink.focus
        }
    }

    var targetBundleIDs: [String] {
        switch self {
        case .antigravity: return ["com.google.antigravity", "com.google.antigravity.ide"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return ["com.openai.chat"]
        case .ollama: return ["com.electron.ollama"]
        default: return ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable"]
        }
    }
}

struct TrackedAgent: Identifiable, Equatable {
    let id: String
    let kind: AgentSourceKind
    let name: String
    let detail: String
    let elapsedSeconds: Int
    let cpuPercent: Double
    let isBuild: Bool
    var startedAt: Date = Date()
    var lastUpdated: Date = Date()

    var elapsedText: String {
        Self.formatElapsed(max(elapsedSeconds, Int(Date().timeIntervalSince(startedAt))))
    }

    static func formatElapsed(_ s: Int) -> String {
        let clamped = max(0, s)
        if clamped >= 3600 { return "\(clamped / 3600)h \(clamped / 60 % 60)m" }
        if clamped >= 60 { return "\(clamped / 60)m \(clamped % 60)s" }
        return "\(clamped)s"
    }
}

struct PendingApproval: Identifiable {
    let id: String
    let agentName: String
    let toolName: String
    let summary: String
    let cwd: String
    let hookEventName: String
    let createdAt = Date()
}

struct AgentFinishedEvent: Identifiable, Equatable {
    let id = UUID()
    let kind: AgentSourceKind
    let name: String
    let detail: String
    let elapsedText: String
    let failed: Bool
    let date = Date()

    init(kind: AgentSourceKind = .custom, name: String, detail: String, elapsedText: String = "", failed: Bool = false) {
        self.kind = kind
        self.name = name
        self.detail = detail
        self.elapsedText = elapsedText
        self.failed = failed
    }
}

@MainActor @Observable
final class AgentMonitor {
    static let shared = AgentMonitor()
    static let hookPort: UInt16 = 47392

    var pendingApprovals: [PendingApproval] = []
    /// Live sessions reported by Antigravity / Claude Code hooks or Ollama.
    var hookedAgents: [TrackedAgent] = []
    /// Running CLI agents detected via process scan.
    var activeAgents: [TrackedAgent] = []
    /// Long-running terminal builds detected via process scan.
    var activeBuilds: [TrackedAgent] = []
    /// Tasks reported via `notchflow://agent?...` URL scheme.
    var customAgents: [TrackedAgent] = []
    /// Completed tasks shown with green ✓ checkmarks until dismissed or cleared.
    var recentEvents: [AgentFinishedEvent] = []
    /// Latest completion shown in the `.agentDone` notch peek.
    var latestDonePeek: AgentFinishedEvent?

    var hookServerRunning = false
    var claudeHooksInstalled = false
    var antigravityHooksInstalled = false
    var hookInstallStatus = ""

    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private let pollQueue = DispatchQueue(label: "notchflow.agents.poll", qos: .utility)
    @ObservationIgnored private var polling = false
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let serverQueue = DispatchQueue(label: "notchflow.agents.server", qos: .userInitiated)
    @ObservationIgnored private var openApprovals: [String: (conn: NWConnection, hookEventName: String, timer: DispatchWorkItem)] = [:]
    @ObservationIgnored private var previousSessions: [String: TrackedAgent] = [:]

    /// Unified list of every currently running AI task, hook session, Ollama model, or build.
    var allRunningTasks: [TrackedAgent] {
        var result: [TrackedAgent] = []
        var seenKinds = Set<AgentSourceKind>()
        for a in customAgents + hookedAgents {
            result.append(a)
            seenKinds.insert(a.kind)
        }
        // Avoid duplicating Antigravity CPU fallback when real Antigravity hooks are already tracking it.
        for a in activeAgents {
            if a.kind == .antigravity && seenKinds.contains(.antigravity) { continue }
            result.append(a)
        }
        result.append(contentsOf: activeBuilds)
        return result
    }

    var totalRunningCount: Int { allRunningTasks.count }

    var cardHeight: CGFloat {
        if !pendingApprovals.isEmpty { return IslandModel.shared.compact ? 156 : 168 }
        let rows = allRunningTasks.count + recentEvents.count
        if rows >= 3 { return 182 }
        if rows >= 1 { return 166 }
        return 144
    }

    func start() {
        checkClaudeHooksInstalled()
        checkAntigravityHooksInstalled()
        if P.agentsEnabled && P.agentClaudeHooks { startHookServer() }
        // Auto-install official Antigravity global hooks once if Antigravity is present on this Mac,
        // or upgrade an older NotchFlow hook config that still included PreToolUse.
        let agyDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config")
        if P.agentsEnabled && FileManager.default.fileExists(atPath: agyDir.path) {
            let needsInstall = !antigravityHooksInstalled && !P.bool("agents.agyAutoSetupDone", false)
            let needsUpgrade = antigravityHooksInstalled && hasLegacyPreToolUseHook()
            if needsInstall || needsUpgrade {
                installAntigravityHooks()
                P.set(true, "agents.agyAutoSetupDone")
            }
        }
        if pollTimer == nil {
            let t = Timer(timeInterval: 3.0, repeats: true) { _ in
                MainActor.assumeIsolated { AgentMonitor.shared.pollProcesses() }
            }
            t.tolerance = 0.6
            RunLoop.main.add(t, forMode: .common)
            pollTimer = t
        }
        pollProcesses()
    }

    func syncSettings() {
        if P.agentsEnabled && P.agentClaudeHooks {
            if !hookServerRunning { startHookServer() }
        } else {
            stopHookServer()
        }
        if !P.agentsEnabled {
            activeAgents = []
            activeBuilds = []
            hookedAgents = []
        } else {
            pollProcesses()
        }
    }

    func stop() {
        pollTimer?.invalidate(); pollTimer = nil
        stopHookServer()
    }

    func pollNow() {
        pollProcesses()
    }

    func dismissEvent(_ id: UUID) {
        withAnimation(Motion.pick(Motion.snappy)) {
            recentEvents.removeAll { $0.id == id }
        }
    }

    func clearCompleted() {
        withAnimation(Motion.pick(Motion.snappy)) {
            recentEvents.removeAll()
        }
    }

    func focusApp(for kind: AgentSourceKind) {
        let running = NSWorkspace.shared.runningApplications
        for bid in kind.targetBundleIDs {
            if let app = running.first(where: { $0.bundleIdentifier?.lowercased() == bid.lowercased() }) {
                app.activate(options: [])
                return
            }
        }
        if kind == .antigravity {
            if let app = running.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains("antigravity") }) {
                app.activate(options: [])
            }
        }
    }

    // MARK: - Managed Live Tasks (Ollama / Hooks)

    func upsertManagedTask(id: String, kind: AgentSourceKind, name: String, detail: String, elapsedSeconds: Int = 0) {
        let now = Date()
        if let idx = hookedAgents.firstIndex(where: { $0.id == id }) {
            let old = hookedAgents[idx]
            let updated = TrackedAgent(
                id: id,
                kind: kind,
                name: name.isEmpty ? old.name : name,
                detail: detail,
                elapsedSeconds: max(elapsedSeconds, Int(now.timeIntervalSince(old.startedAt))),
                cpuPercent: old.cpuPercent,
                isBuild: false,
                startedAt: old.startedAt,
                lastUpdated: now
            )
            hookedAgents[idx] = updated
        } else {
            let item = TrackedAgent(
                id: id,
                kind: kind,
                name: name,
                detail: detail,
                elapsedSeconds: elapsedSeconds,
                cpuPercent: 0,
                isBuild: false,
                startedAt: now.addingTimeInterval(-TimeInterval(max(0, elapsedSeconds))),
                lastUpdated: now
            )
            withAnimation(Motion.pick(Motion.snappy)) {
                hookedAgents.insert(item, at: 0)
            }
        }
    }

    func finishManagedTask(id: String, kind: AgentSourceKind, name: String, detail: String, failed: Bool = false, notifyPeek: Bool = true) {
        var elapsedStr = ""
        var resolvedName = name
        if let idx = hookedAgents.firstIndex(where: { $0.id == id }) {
            let prev = hookedAgents[idx]
            let secs = max(prev.elapsedSeconds, Int(Date().timeIntervalSince(prev.startedAt)))
            if secs >= 1 { elapsedStr = TrackedAgent.formatElapsed(secs) }
            if resolvedName.isEmpty { resolvedName = prev.name }
            withAnimation(Motion.pick(Motion.snappy)) {
                _ = hookedAgents.remove(at: idx)
            }
        }
        recordFinished(kind: kind, name: resolvedName, detail: detail, elapsedText: elapsedStr, failed: failed, notifyPeek: notifyPeek)
    }

    // MARK: - URL Scheme (notchflow://agent?id=...&name=...&status=...&done=1)

    func receiveURL(_ url: URL) {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return }
        func q(_ n: String) -> String? { items.first { $0.name == n }?.value }
        let id = q("id") ?? q("name") ?? "custom"
        let name = q("name") ?? "Agent"
        let status = q("status") ?? "Working…"
        if q("done") == "1" {
            var elapsed = ""
            if let existing = customAgents.first(where: { $0.id == id }) {
                let s = Int(Date().timeIntervalSince(existing.startedAt))
                if s >= 1 { elapsed = TrackedAgent.formatElapsed(s) }
            }
            customAgents.removeAll { $0.id == id }
            recordFinished(kind: .custom, name: name, detail: status, elapsedText: elapsed, failed: q("error") == "1", notifyPeek: true)
        } else {
            let existingStart = customAgents.first(where: { $0.id == id })?.startedAt ?? Date()
            let item = TrackedAgent(id: id, kind: .custom, name: name, detail: status, elapsedSeconds: Int(Date().timeIntervalSince(existingStart)), cpuPercent: 0, isBuild: false, startedAt: existingStart, lastUpdated: Date())
            if let i = customAgents.firstIndex(where: { $0.id == id }) { customAgents[i] = item }
            else { customAgents.insert(item, at: 0) }
        }
    }

    // MARK: - Claude Code Approval Decisions

    func decide(_ id: String, behavior: String?) {
        guard let entry = openApprovals.removeValue(forKey: id) else {
            pendingApprovals.removeAll { $0.id == id }
            return
        }
        entry.timer.cancel()
        pendingApprovals.removeAll { $0.id == id }

        let body: String
        if let behavior {
            if entry.hookEventName == "PreToolUse" {
                let decision = behavior == "allow" ? "allow" : "deny"
                body = "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"permissionDecision\":\"\(decision)\"}}"
            } else {
                body = "{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"\(behavior)\"}}}"
            }
        } else {
            body = "{}"
        }

        Self.sendHTTPResponse(on: entry.conn, status: "200 OK", body: body)
        haptic(.alignment)
    }

    // MARK: - Local Loopback Hook Server (127.0.0.1:47392)

    private func startHookServer() {
        guard listener == nil else { return }
        guard let port = NWEndpoint.Port(rawValue: Self.hookPort) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { state in
                Task { @MainActor in
                    switch state {
                    case .ready: AgentMonitor.shared.hookServerRunning = true
                    case .failed, .cancelled: AgentMonitor.shared.hookServerRunning = false
                    default: break
                    }
                }
            }
            l.newConnectionHandler = { conn in
                Self.handleConnection(conn)
            }
            l.start(queue: serverQueue)
            listener = l
        } catch {
            hookServerRunning = false
        }
    }

    private func stopHookServer() {
        listener?.cancel()
        listener = nil
        hookServerRunning = false
        for (id, _) in openApprovals { decide(id, behavior: nil) }
    }

    nonisolated private static func handleConnection(_ conn: NWConnection) {
        conn.start(queue: DispatchQueue.global(qos: .userInitiated))
        var buffer = Data()
        func receiveMore() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let data { buffer.append(data) }
                if let req = parseHTTP(buffer) {
                    routeHTTP(req, on: conn)
                    return
                }
                if isComplete || error != nil || buffer.count > 262_144 {
                    sendHTTPResponse(on: conn, status: "400 Bad Request", body: "{}")
                    return
                }
                receiveMore()
            }
        }
        receiveMore()
    }

    private struct HTTPReq {
        let method: String
        let path: String
        let body: Data
    }

    nonisolated private static func parseHTTP(_ data: Data) -> HTTPReq? {
        let sep = Data([13, 10, 13, 10])
        guard let headerEnd = data.range(of: sep) else { return nil }
        let headerStr = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]), path = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            let low = line.lowercased()
            if low.hasPrefix("content-length:") {
                contentLength = Int(low.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let bodyStart = headerEnd.upperBound
        guard data.count - bodyStart >= contentLength else { return nil }
        let body = data.subdata(in: bodyStart..<(bodyStart + contentLength))
        return HTTPReq(method: method, path: path, body: body)
    }

    nonisolated private static func routeHTTP(_ req: HTTPReq, on conn: NWConnection) {
        if req.path == "/health" {
            sendHTTPResponse(on: conn, status: "200 OK", body: "{\"ok\":true}")
            return
        }
        let json = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]

        // Official Antigravity lifecycle hooks (~/.gemini/config/hooks.json)
        if req.path == "/hook/agy" {
            // Respond immediately so Antigravity never waits.
            sendHTTPResponse(on: conn, status: "200 OK", body: "{}")
            let eventName = json["hookEventName"] as? String ?? ""
            let rootConv = (json["rootConversationId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (json["conversationId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "default"
            let cwd = json["cwd"] as? String ?? ""
            let wsPaths = json["workspacePaths"] as? [String] ?? []
            let folderPath = !cwd.isEmpty ? cwd : (wsPaths.first ?? "")
            let project = folderPath.isEmpty ? "" : URL(fileURLWithPath: folderPath).lastPathComponent
            let name = project.isEmpty ? "Antigravity" : "Antigravity · \(project)"
            let lastInput = (json["lastUserInput"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let toolCall = json["toolCall"] as? [String: Any]
            let toolName = toolCall?["name"] as? String ?? ""
            let toolArgs = toolCall?["args"] as? [String: Any] ?? [:]
            let fullyIdle = json["fullyIdle"] as? Bool ?? true
            let termReason = json["terminationReason"] as? String ?? ""
            let errMsg = json["error"] as? String ?? ""
            let taskID = "agy-\(rootConv)"

            Task { @MainActor in
                let m = AgentMonitor.shared
                switch eventName {
                case "SessionStart":
                    m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: "Starting session…")
                case "PreInvocation":
                    let detail = !lastInput.isEmpty ? String(lastInput.prefix(54)) : "Thinking…"
                    m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: detail)
                case "PreToolUse":
                    let detail = Self.humanAntigravityTool(toolName, args: toolArgs)
                    m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: detail)
                case "PostToolUse":
                    let toolLabel = toolName.isEmpty ? "Working…" : Self.humanAntigravityTool(toolName, args: toolArgs)
                    let detail = errMsg.isEmpty ? toolLabel : "Handling error…"
                    m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: detail)
                case "PostInvocation":
                    m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: "Responding…")
                case "Stop":
                    if !fullyIdle {
                        m.upsertManagedTask(id: taskID, kind: .antigravity, name: name, detail: "Waiting on background task…")
                    } else {
                        let failed = !errMsg.isEmpty || termReason == "ERROR"
                        let canceled = termReason == "USER_CANCELED"
                        let detail = failed ? (errMsg.isEmpty ? "Stopped with error" : String(errMsg.prefix(48)))
                            : (canceled ? "Cancelled" : "Work done")
                        m.finishManagedTask(id: taskID, kind: .antigravity, name: name, detail: detail, failed: failed, notifyPeek: !canceled)
                        // Refresh live Antigravity quota right after a turn finishes!
                        ProviderUsageMonitor.shared.scanNow(forceQuota: true)
                    }
                default:
                    break
                }
            }
            return
        }

        if req.path == "/hook/permission" {
            let tool = json["tool_name"] as? String ?? "Tool"
            let eventName = json["hook_event_name"] as? String ?? "PermissionRequest"
            let cwd = json["cwd"] as? String ?? ""
            let input = json["tool_input"] as? [String: Any] ?? [:]
            let summary = summarizeTool(tool, input: input)
            let project = cwd.isEmpty ? "Claude Code" : URL(fileURLWithPath: cwd).lastPathComponent

            Task { @MainActor in
                let monitor = AgentMonitor.shared
                let id = UUID().uuidString
                let approval = PendingApproval(
                    id: id,
                    agentName: "Claude · \(project)",
                    toolName: tool,
                    summary: summary,
                    cwd: cwd,
                    hookEventName: eventName
                )
                let timeout = DispatchWorkItem {
                    AgentMonitor.shared.decide(id, behavior: nil)
                }
                monitor.openApprovals[id] = (conn, eventName, timeout)
                withAnimation(Motion.pick(Motion.morph)) {
                    monitor.pendingApprovals.insert(approval, at: 0)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: timeout)
                haptic(.levelChange)
                if P.agentAutoExpandApproval {
                    IslandController.shared?.open(.agents, pinned: true)
                } else {
                    LiveCenter.shared.post(title: "Claude wants to run \(tool)", detail: summary, kind: "notification", notify: false)
                }
            }
            return
        }

        if req.path == "/hook/event" {
            let eventName = json["hook_event_name"] as? String ?? ""
            let sessionID = json["session_id"] as? String ?? "default"
            let cwd = json["cwd"] as? String ?? ""
            let project = cwd.isEmpty ? "Claude Code" : URL(fileURLWithPath: cwd).lastPathComponent
            let message = json["message"] as? String ?? ""
            let tool = json["tool_name"] as? String ?? ""
            let input = json["tool_input"] as? [String: Any] ?? [:]
            let taskID = "claude-\(sessionID)"
            let label = cwd.isEmpty ? "Claude Code" : "Claude · \(project)"
            sendHTTPResponse(on: conn, status: "200 OK", body: "{}")
            Task { @MainActor in
                let m = AgentMonitor.shared
                switch eventName {
                case "UserPromptSubmit":
                    let prompt = (json["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    m.upsertManagedTask(id: taskID, kind: .claude, name: label, detail: prompt.isEmpty ? "Thinking…" : String(prompt.prefix(54)))
                case "PreToolUse":
                    m.upsertManagedTask(id: taskID, kind: .claude, name: label, detail: "\(tool): \(summarizeTool(tool, input: input))")
                case "PostToolUse":
                    m.upsertManagedTask(id: taskID, kind: .claude, name: label, detail: "Continuing…")
                case "Stop", "SubagentStop":
                    m.finishManagedTask(id: taskID, kind: .claude, name: label, detail: "Work done", notifyPeek: true)
                    ProviderUsageMonitor.shared.scanNow()
                case "Notification":
                    if !message.isEmpty {
                        LiveCenter.shared.post(title: label, detail: message, kind: "notification", notify: false)
                    }
                default:
                    break
                }
            }
            return
        }

        sendHTTPResponse(on: conn, status: "404 Not Found", body: "{}")
    }

    nonisolated private static func humanAntigravityTool(_ name: String, args: [String: Any]) -> String {
        switch name {
        case "run_command":
            if let s = args["toolSummary"] as? String, !s.isEmpty { return s }
            if let cmd = args["CommandLine"] as? String, !cmd.isEmpty { return "Running: \(String(cmd.prefix(38)))" }
            return "Running command…"
        case "edit_file":
            if let p = args["Path"] as? String { return "Editing \(URL(fileURLWithPath: p).lastPathComponent)" }
            return "Editing file…"
        case "write_file":
            if let p = args["Path"] as? String { return "Writing \(URL(fileURLWithPath: p).lastPathComponent)" }
            return "Writing file…"
        case "read_file":
            if let p = args["Path"] as? String { return "Reading \(URL(fileURLWithPath: p).lastPathComponent)" }
            return "Reading file…"
        case "search_web":
            if let q = args["query"] as? String, !q.isEmpty { return "Searching: \(String(q.prefix(34)))" }
            return "Searching web…"
        case "invoke_subagent":
            if let r = args["Role"] as? String, !r.isEmpty { return "Subagent: \(r)" }
            return "Running subagent…"
        default:
            return name.isEmpty ? "Working…" : name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    nonisolated private static func summarizeTool(_ tool: String, input: [String: Any]) -> String {
        if let cmd = input["command"] as? String, !cmd.isEmpty { return cmd }
        if let path = input["file_path"] as? String ?? input["path"] as? String {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        if let desc = input["description"] as? String, !desc.isEmpty { return desc }
        if let url = input["url"] as? String, !url.isEmpty { return url }
        if let firstVal = input.values.compactMap({ $0 as? String }).first, !firstVal.isEmpty { return String(firstVal.prefix(90)) }
        return "Permission requested"
    }

    nonisolated private static func sendHTTPResponse(on conn: NWConnection, status: String, body: String) {
        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(bodyData)
        conn.send(content: payload, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - One-Click Antigravity Global Hook Installer (~/.gemini/config/hooks.json)

    private static var agyHookScriptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".notchflow/agy-hook.sh")
    }
    private static var agyHooksConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/hooks.json")
    }

    func checkAntigravityHooksInstalled() {
        guard let data = try? Data(contentsOf: Self.agyHooksConfigURL),
              let str = String(data: data, encoding: .utf8) else {
            antigravityHooksInstalled = false
            return
        }
        antigravityHooksInstalled = str.contains("agy-hook.sh")
    }

    private func hasLegacyPreToolUseHook() -> Bool {
        guard let data = try? Data(contentsOf: Self.agyHooksConfigURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = obj["notchflow-monitor"] as? [String: Any] else { return false }
        return entry["PreToolUse"] != nil
    }

    func installAntigravityHooks() {
        let fm = FileManager.default
        let scriptDir = Self.agyHookScriptURL.deletingLastPathComponent()
        let configDir = Self.agyHooksConfigURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: scriptDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: configDir, withIntermediateDirectories: true)

            let script = """
            #!/bin/zsh
            # NotchFlow notch live activity bridge for Antigravity hooks (non-gating pass-through).
            PAYLOAD="$(cat)"
            /usr/bin/curl -sS --connect-timeout 0.15 --max-time 0.45 -X POST -H 'Content-Type: application/json' --data-binary "$PAYLOAD" "http://127.0.0.1:\(Self.hookPort)/hook/agy" >/dev/null 2>&1 || true
            printf '{}\\n'

            """
            try script.write(to: Self.agyHookScriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.agyHookScriptURL.path)

            var root: [String: Any] = [:]
            if let existing = try? Data(contentsOf: Self.agyHooksConfigURL),
               let obj = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
                root = obj
            }

            let cmd = "\"\(Self.agyHookScriptURL.path)\""
            let directHandler: [[String: Any]] = [["type": "command", "command": cmd, "timeout": 3]]
            let toolMatcherGroup: [[String: Any]] = [["matcher": "", "hooks": directHandler]]

            // Only register non-blocking lifecycle events (never PreToolUse) so NotchFlow can never gate tool calls.
            root["notchflow-monitor"] = [
                "enabled": true,
                "SessionStart": directHandler,
                "PreInvocation": directHandler,
                "PostToolUse": toolMatcherGroup,
                "Stop": directHandler,
            ]

            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try out.write(to: Self.agyHooksConfigURL, options: .atomic)
            antigravityHooksInstalled = true
            hookInstallStatus = "Antigravity live hooks connected (~/.gemini/config/hooks.json)."
            if !hookServerRunning { startHookServer() }
        } catch {
            hookInstallStatus = "Couldn't connect Antigravity hooks: \(error.localizedDescription)"
        }
    }

    func uninstallAntigravityHooks() {
        guard let existing = try? Data(contentsOf: Self.agyHooksConfigURL),
              var root = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
            antigravityHooksInstalled = false
            return
        }
        root.removeValue(forKey: "notchflow-monitor")
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: Self.agyHooksConfigURL, options: .atomic)
        }
        antigravityHooksInstalled = false
        hookInstallStatus = "Removed NotchFlow hooks from ~/.gemini/config/hooks.json."
    }

    // MARK: - One-Click Claude Code Hook Installer (~/.claude/settings.json)

    private static var hookScriptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".notchflow/claude-hook.sh")
    }
    private static var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }

    func checkClaudeHooksInstalled() {
        guard let data = try? Data(contentsOf: Self.claudeSettingsURL),
              let str = String(data: data, encoding: .utf8) else {
            claudeHooksInstalled = false
            return
        }
        claudeHooksInstalled = str.contains("claude-hook.sh")
    }

    func installClaudeHooks() {
        let fm = FileManager.default
        let scriptDir = Self.hookScriptURL.deletingLastPathComponent()
        let claudeDir = Self.claudeSettingsURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: scriptDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)

            let script = """
            #!/bin/zsh
            # NotchFlow notch bridge for Claude Code hooks. Fails open ({}) if NotchFlow isn't running.
            ENDPOINT="${1:-event}"
            PAYLOAD="$(cat)"
            RESP="$(/usr/bin/curl -sS --max-time 95 -X POST -H 'Content-Type: application/json' --data-binary "$PAYLOAD" "http://127.0.0.1:\(Self.hookPort)/hook/$ENDPOINT" 2>/dev/null)"
            if [ -n "$RESP" ]; then
              printf '%s\\n' "$RESP"
            else
              printf '{}\\n'
            fi
            """
            try script.write(to: Self.hookScriptURL, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.hookScriptURL.path)

            var root: [String: Any] = [:]
            if let existing = try? Data(contentsOf: Self.claudeSettingsURL),
               let obj = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] {
                root = obj
            }
            var hooks = root["hooks"] as? [String: Any] ?? [:]

            func addHook(event: String, arg: String) {
                var list = hooks[event] as? [[String: Any]] ?? []
                let cmd = "\"\(Self.hookScriptURL.path)\" \(arg)"
                let already = list.contains { entry in
                    (entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("claude-hook.sh") == true } == true
                }
                if !already {
                    list.append([
                        "matcher": "",
                        "hooks": [["type": "command", "command": cmd]],
                    ])
                }
                hooks[event] = list
            }

            addHook(event: "PermissionRequest", arg: "permission")
            addHook(event: "UserPromptSubmit", arg: "event")
            addHook(event: "PreToolUse", arg: "event")
            addHook(event: "Stop", arg: "event")
            addHook(event: "Notification", arg: "event")
            root["hooks"] = hooks

            let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try out.write(to: Self.claudeSettingsURL, options: .atomic)
            claudeHooksInstalled = true
            hookInstallStatus = "Installed in ~/.claude/settings.json. Restart Claude Code sessions to activate."
            if !hookServerRunning { startHookServer() }
        } catch {
            hookInstallStatus = "Couldn't install hooks: \(error.localizedDescription)"
        }
    }

    func uninstallClaudeHooks() {
        guard let existing = try? Data(contentsOf: Self.claudeSettingsURL),
              var root = try? JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var hooks = root["hooks"] as? [String: Any] else {
            claudeHooksInstalled = false
            return
        }
        for key in Array(hooks.keys) {
            if let list = hooks[key] as? [[String: Any]] {
                let filtered = list.filter { entry in
                    !((entry["hooks"] as? [[String: Any]])?.contains { ($0["command"] as? String)?.contains("claude-hook.sh") == true } == true)
                }
                if filtered.isEmpty { hooks.removeValue(forKey: key) } else { hooks[key] = filtered }
            }
        }
        root["hooks"] = hooks
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: Self.claudeSettingsURL, options: .atomic)
        }
        claudeHooksInstalled = false
        hookInstallStatus = "Removed NotchFlow hooks from ~/.claude/settings.json."
    }

    // MARK: - Process & Build Watcher

    private func pollProcesses() {
        guard P.agentsEnabled, !LockCards.isLocked, !polling else { return }

        // Expire any stale hooked session whose app crashed without firing Stop (> 10 min silent).
        let staleCutoff = Date().addingTimeInterval(-600)
        if hookedAgents.contains(where: { $0.kind != .ollama && $0.lastUpdated < staleCutoff }) {
            hookedAgents.removeAll { $0.kind != .ollama && $0.lastUpdated < staleCutoff }
        }

        let watchCLI = P.agentWatchCLI
        let watchBuilds = P.agentWatchBuilds
        guard watchCLI || watchBuilds else {
            if !activeAgents.isEmpty { activeAgents = [] }
            if !activeBuilds.isEmpty { activeBuilds = [] }
            return
        }
        let buildThreshold = max(3, Int(P.agentBuildThreshold))
        let myPID = ProcessInfo.processInfo.processIdentifier
        polling = true

        pollQueue.async {
            let (agents, builds) = Self.scanProcesses(watchCLI: watchCLI, watchBuilds: watchBuilds, buildThreshold: buildThreshold, excludePID: myPID)
            Task { @MainActor in
                let m = AgentMonitor.shared
                m.polling = false
                m.reconcile(agents: agents, builds: builds)
            }
        }
    }

    private func reconcile(agents: [TrackedAgent], builds: [TrackedAgent]) {
        let currentAll = Dictionary(uniqueKeysWithValues: (agents + builds).map { ($0.id, $0) })

        // Notify with green ✓ checkmark + notch peek when a tracked agent or build finishes.
        for (id, prev) in previousSessions where currentAll[id] == nil {
            if prev.elapsedSeconds >= 8 {
                recordFinished(
                    kind: prev.kind,
                    name: prev.name,
                    detail: prev.isBuild ? "Build finished" : "Work done",
                    elapsedText: prev.elapsedText,
                    failed: false,
                    notifyPeek: true
                )
            }
        }
        previousSessions = currentAll

        if activeAgents != agents {
            withAnimation(Motion.snappy) { activeAgents = agents }
        }
        if activeBuilds != builds {
            withAnimation(Motion.snappy) { activeBuilds = builds }
        }
    }

    private func recordFinished(kind: AgentSourceKind, name: String, detail: String, elapsedText: String = "", failed: Bool = false, notifyPeek: Bool = true) {
        let ev = AgentFinishedEvent(kind: kind, name: name, detail: detail, elapsedText: elapsedText, failed: failed)
        withAnimation(Motion.pick(Motion.snappy)) {
            recentEvents.insert(ev, at: 0)
            if recentEvents.count > 12 { recentEvents.removeLast(recentEvents.count - 12) }
        }
        if notifyPeek {
            latestDonePeek = ev
            IslandModel.shared.showPeek(.agentDone, seconds: 4.0)
            haptic(.alignment)
        }
    }

    nonisolated private static func scanProcesses(watchCLI: Bool, watchBuilds: Bool, buildThreshold: Int, excludePID: Int32) -> ([TrackedAgent], [TrackedAgent]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,etime=,pcpu=,comm=,args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return ([], []) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        var agents: [TrackedAgent] = []
        var builds: [TrackedAgent] = []
        var seenAntigravity = false
        let now = Date()

        let buildBins: Set<String> = [
            "swiftc", "xcodebuild", "cargo", "rustc", "cmake", "make", "ninja",
            "npm", "pnpm", "yarn", "bun", "pytest", "gradle", "mvn", "docker", "go", "brew"
        ]

        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard parts.count >= 5,
                  let pid = Int32(parts[0]), pid != excludePID else { continue }
            let elapsed = parseEtime(String(parts[1]))
            let cpu = Double(parts[2]) ?? 0
            let comm = URL(fileURLWithPath: String(parts[3])).lastPathComponent
            let args = String(parts[4])
            let lowComm = comm.lowercased()
            let lowArgs = args.lowercased()
            let started = now.addingTimeInterval(-TimeInterval(elapsed))

            // 1. Coding Agents
            if watchCLI {
                if lowComm == "claude" || (lowComm == "node" && lowArgs.contains("@anthropic-ai/claude-code")) {
                    agents.append(TrackedAgent(id: "cli-\(pid)", kind: .claude, name: "Claude Code", detail: shortArgDetail(args, fallback: "Active session"), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: false, startedAt: started))
                    continue
                }
                if lowComm == "gemini" || (lowComm == "node" && lowArgs.contains("gemini-cli")) {
                    agents.append(TrackedAgent(id: "cli-\(pid)", kind: .gemini, name: "Gemini CLI", detail: shortArgDetail(args, fallback: "Active session"), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: false, startedAt: started))
                    continue
                }
                if lowComm == "codex" || (lowComm == "node" && lowArgs.contains("/codex")) {
                    agents.append(TrackedAgent(id: "cli-\(pid)", kind: .codex, name: "Codex", detail: shortArgDetail(args, fallback: "Active session"), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: false, startedAt: started))
                    continue
                }
                if lowComm == "aider" || lowArgs.contains("/bin/aider") || lowArgs.contains(" -m aider") {
                    agents.append(TrackedAgent(id: "cli-\(pid)", kind: .aider, name: "Aider", detail: shortArgDetail(args, fallback: "Coding session"), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: false, startedAt: started))
                    continue
                }
                if (lowComm == "agy" || lowComm.contains("antigravity") || lowArgs.contains("language_server_macos")) && cpu >= 4.0 && !seenAntigravity {
                    // Exclude short `agy usage` quota checks spawned by NotchFlow itself.
                    if lowArgs.contains(" usage ") || lowArgs.hasSuffix(" usage") || lowArgs.contains("usage --json") { continue }
                    seenAntigravity = true
                    agents.append(TrackedAgent(id: "ag-active", kind: .antigravity, name: "Antigravity", detail: String(format: "Working · %.0f%% CPU", cpu), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: false, startedAt: started))
                    continue
                }
            }

            // 2. General Terminal / Background Build Watcher
            if watchBuilds && elapsed >= buildThreshold && buildBins.contains(lowComm) {
                if lowComm == "docker" && cpu < 1.0 && elapsed > 3600 { continue }
                builds.append(TrackedAgent(id: "bld-\(pid)", kind: .build, name: comm, detail: shortArgDetail(args, fallback: "Running…"), elapsedSeconds: elapsed, cpuPercent: cpu, isBuild: true, startedAt: started))
            }
        }

        return (agents, Array(builds.prefix(4)))
    }

    nonisolated static func parseEtime(_ s: String) -> Int {
        var days = 0
        var rest = s
        if let dash = rest.firstIndex(of: "-") {
            days = Int(rest[..<dash]) ?? 0
            rest = String(rest[rest.index(after: dash)...])
        }
        let nums = rest.split(separator: ":").compactMap { Int($0) }
        switch nums.count {
        case 2: return days * 86400 + nums[0] * 60 + nums[1]
        case 3: return days * 86400 + nums[0] * 3600 + nums[1] * 60 + nums[2]
        default: return 0
        }
    }

    nonisolated private static func shortArgDetail(_ args: String, fallback: String) -> String {
        let parts = args.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count > 1 else { return fallback }
        let tail = parts.dropFirst().prefix(4).joined(separator: " ")
        return tail.isEmpty ? fallback : String(tail.prefix(58))
    }
}

// MARK: - Interactive AI Dock Card

struct AgentsCard: View {
    var body: some View {
        let m = AgentMonitor.shared
        let usage = ProviderUsageMonitor.shared
        let running = m.allRunningTasks
        let done = m.recentEvents

        VStack(spacing: 6) {
            if let approval = m.pendingApprovals.first {
                ApprovalCardRow(approval: approval, extraCount: m.pendingApprovals.count - 1)
            } else {
                // Header: AI Dock + live counts + Clear ✓ + Refresh
                HStack(spacing: 6) {
                    Text("AI Dock")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Ink.secondary)

                    if !running.isEmpty {
                        HStack(spacing: 4) {
                            Circle().fill(Color(red: 0.42, green: 0.72, blue: 1.0)).frame(width: 5, height: 5)
                            Text("\(running.count) running")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color(red: 0.52, green: 0.80, blue: 1.0))
                        }
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Color(red: 0.42, green: 0.72, blue: 1.0).opacity(0.16)))
                    }
                    if !done.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                            Text("\(done.count) done")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(Ink.focus)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Ink.focus.opacity(0.14)))
                    }

                    Spacer()

                    if !done.isEmpty {
                        Button("Clear ✓") { m.clearCompleted(); haptic() }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Ink.secondary)
                            .padding(.horizontal, 7).frame(height: 18)
                            .background(Capsule().fill(Ink.fill))
                            .buttonStyle(.plain)
                            .help("Clear finished tasks")
                    }

                    if usage.scanning {
                        ProgressView().controlSize(.mini).scaleEffect(0.68).frame(width: 18, height: 18)
                    } else {
                        Button {
                            m.pollNow()
                            usage.scanNow(forceQuota: true)
                            haptic(.alignment)
                        } label: {
                            Image(systemName: "arrow.clockwise").font(.system(size: 9.5, weight: .bold))
                        }
                        .buttonStyle(IconButtonStyle(size: 18, filled: true))
                        .help("Refresh live AI quotas & running processes")
                    }
                }
                .frame(height: 18)

                // Compact 4-provider Live Remaining Quota Fuel Strip
                HStack(spacing: 5) {
                    ForEach(usage.snapshots) { snap in
                        ProviderQuotaPill(snapshot: snap)
                    }
                }

                // Live Processes (spinning) + Completed Work (green ✓ checkmarks)
                if running.isEmpty && done.isEmpty {
                    DockIdleRow(agyConnected: m.antigravityHooksInstalled, claudeConnected: m.claudeHooksInstalled)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4) {
                            ForEach(running) { task in
                                RunningTaskRow(task: task)
                            }
                            ForEach(done.prefix(6)) { ev in
                                CompletedTaskRow(event: ev)
                            }
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { usage.scanNow() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                usage.scanNow()
            }
        }
    }
}

private struct ProviderQuotaPill: View {
    let snapshot: ProviderSnapshot
    @State private var hover = false

    private func barColor(_ rem: Double) -> Color {
        if rem <= 0.12 { return Color.red.opacity(0.9) }
        if rem <= 0.25 { return Ink.alarm }
        return snapshot.id.tint
    }

    var body: some View {
        let p = snapshot.id
        Button {
            switch p {
            case .gemini:
                ProviderUsageMonitor.shared.scanNow(forceQuota: true)
                haptic(.alignment)
            case .ollama:
                ProviderUsageMonitor.shared.scanNow()
                haptic(.alignment)
            case .claude, .chatgpt:
                ProviderAccountWindow.shared.show(p)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    Image(systemName: p.symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(p.tint)
                    Text(p.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Ink.primary)
                        .lineLimit(1)
                    Spacer(minLength: 1)
                    Circle()
                        .fill(snapshot.active ? Ink.focus : Ink.quaternary)
                        .frame(width: 4.5, height: 4.5)
                }

                Text(snapshot.limitText)
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(snapshot.remainingFraction != nil ? Ink.primary.opacity(0.92) : Ink.tertiary)
                    .lineLimit(1)

                GeometryReader { geo in
                    let rem = max(0, min(1, snapshot.remainingFraction ?? 0))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.11))
                        if snapshot.remainingFraction != nil {
                            Capsule()
                                .fill(barColor(rem))
                                .frame(width: max(rem > 0 ? 4 : 0, geo.size.width * rem))
                        }
                    }
                }
                .frame(height: 3)
            }
            .padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hover ? Ink.fillHover : Ink.well))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(snapshot.active ? p.tint.opacity(0.38) : Color.white.opacity(hover ? 0.16 : 0.06), lineWidth: 0.7))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .contextMenu {
            Button("Refresh Quota Now") { ProviderUsageMonitor.shared.scanNow(forceQuota: true) }
            if p != .ollama {
                Button("Open Account & Sync Window…") { ProviderAccountWindow.shared.show(p) }
            }
            if p == .gemini {
                Button("Focus Antigravity") { AgentMonitor.shared.focusApp(for: .antigravity) }
            } else if p == .claude {
                Button("Focus Claude") { AgentMonitor.shared.focusApp(for: .claude) }
            }
        }
        .help("\(p.title) · \(snapshot.detailText)")
    }
}

private struct RunningTaskRow: View {
    let task: TrackedAgent
    @State private var hover = false

    var body: some View {
        Button {
            AgentMonitor.shared.focusApp(for: task.kind)
            haptic()
        } label: {
            HStack(spacing: 7) {
                SpinningRing(tint: task.kind.tint)
                    .frame(width: 14, height: 14)

                Image(systemName: task.kind.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(task.kind.tint)
                    .frame(width: 12)

                Text(task.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)

                Text(task.detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("Running")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(task.kind.tint)
                    .padding(.horizontal, 6).frame(height: 16)
                    .background(Capsule().fill(task.kind.tint.opacity(0.16)))
            }
            .padding(.horizontal, 8).frame(height: 25)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fillHover : task.kind.tint.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(task.kind.tint.opacity(0.24), lineWidth: 0.6))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("Click to focus \(task.name)")
    }
}

private struct CompletedTaskRow: View {
    let event: AgentFinishedEvent
    @State private var hover = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: event.failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(event.failed ? Ink.alarm : Ink.focus)
                .frame(width: 14, height: 14)

            Text(event.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Ink.primary.opacity(0.9))
                .lineLimit(1)

            Text(event.detail)
                .font(.system(size: 10.5))
                .foregroundStyle(Ink.secondary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if hover {
                Button { AgentMonitor.shared.dismissEvent(event.id); haptic() } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(IconButtonStyle(size: 16, filled: true))
                .help("Dismiss")
            } else {
                Text(ProviderUsageMonitor.shortAgo(event.date))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Ink.tertiary)
            }
        }
        .padding(.horizontal, 8).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Ink.fillHover : Ink.well))
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover = h } }
    }
}

private struct DockIdleRow: View {
    let agyConnected: Bool
    let claudeConnected: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 12))
                .foregroundStyle(Ink.focus.opacity(0.85))
            VStack(alignment: .leading, spacing: 1) {
                Text("No AI tasks running right now")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Ink.primary.opacity(0.88))
                Text(agyConnected ? "Live hooks active · tasks spin while working & tick ✓ when done" : "Connect hooks for live start/done tracking in the notch")
                    .font(.system(size: 10))
                    .foregroundStyle(Ink.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !agyConnected {
                Button("Connect AGY") { AgentMonitor.shared.installAntigravityHooks(); haptic(.alignment) }
                    .buttonStyle(ChipButtonStyle(prominent: true, tint: Color(red: 0.42, green: 0.72, blue: 1.0)))
            } else if !claudeConnected {
                Button("Claude Hooks") { AgentMonitor.shared.installClaudeHooks(); haptic(.alignment) }
                    .buttonStyle(ChipButtonStyle())
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Ink.well))
    }
}

private struct SpinningRing: View {
    let tint: Color
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0.12, to: 0.85)
            .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.95).repeatForever(autoreverses: false)) {
                    spin = true
                }
            }
    }
}

private struct ApprovalCardRow: View {
    let approval: PendingApproval
    let extraCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Ink.alarm)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Ink.alarm.opacity(0.18)))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(approval.agentName).font(.system(size: 12, weight: .semibold))
                        Text("wants to run \(approval.toolName)")
                            .font(.system(size: 12)).foregroundStyle(Ink.secondary)
                    }
                    if extraCount > 0 {
                        Text("+\(extraCount) more waiting").font(.system(size: 10.5)).foregroundStyle(Ink.alarm)
                    }
                }
                Spacer()
            }

            Text(approval.summary)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Ink.primary)
                .lineLimit(2)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.black.opacity(0.32)))

            HStack(spacing: 8) {
                Button { AgentMonitor.shared.decide(approval.id, behavior: "allow") } label: {
                    Label("Allow", systemImage: "checkmark")
                }
                .buttonStyle(ChipButtonStyle(prominent: true, tint: Ink.focus))

                Button { AgentMonitor.shared.decide(approval.id, behavior: "deny") } label: {
                    Label("Deny", systemImage: "xmark")
                }
                .buttonStyle(ChipButtonStyle(tinted: .red))

                Spacer()

                Button("Terminal") { AgentMonitor.shared.decide(approval.id, behavior: nil) }
                    .buttonStyle(ChipButtonStyle())
                    .help("Pass this prompt back to your terminal")
            }
        }
    }
}
