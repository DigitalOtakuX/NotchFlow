// Settings pane for NotchFlow's AI Dock (live remaining limits, Antigravity & Claude Code hooks,
// process/build watcher) and offline Drop-to-Convert output folder.

import AppKit
import SwiftUI

struct AgentsPane: View {
    @AppStorage("agents.enabled") private var enabled = true
    @AppStorage("agents.claudeHooks") private var claudeHooks = true
    @AppStorage("agents.autoExpandApproval") private var autoExpand = true
    @AppStorage("agents.watchCLI") private var watchCLI = true
    @AppStorage("agents.watchBuilds") private var watchBuilds = true
    @AppStorage("agents.buildThreshold") private var buildThreshold = 10.0
    @AppStorage("usage.claudePlan") private var claudePlan = ClaudePlanTier.pro.rawValue
    @AppStorage("ai.ollamaURL") private var ollamaURL = "http://127.0.0.1:11434"
    @AppStorage("convert.output") private var convertOutput = "beside"

    var body: some View {
        let m = AgentMonitor.shared
        Form {
            Section {
                PaneHeader(
                    pane: .agents,
                    detail: "Track live AI remaining quotas, monitor Antigravity, Claude Code, Codex, Ollama, and long terminal builds with ✓ completion peeks, and configure offline Drop-to-Convert."
                )
            }

            Section {
                HStack(spacing: 8) {
                    Button { ProviderUsageMonitor.shared.scanNow(forceQuota: true) } label: { Label("Refresh AGY Quota", systemImage: "arrow.clockwise") }
                    Button { ProviderAccountWindow.shared.show(.claude) } label: { Label("Claude Sync", systemImage: "sparkle") }
                    Button { ProviderAccountWindow.shared.show(.chatgpt) } label: { Label("ChatGPT Sync", systemImage: "bubble.left.and.sparkles.fill") }
                }
                if let q = ProviderUsageMonitor.shared.agyQuota {
                    if let g5 = q.gemini5h {
                        LabeledContent("Antigravity Gemini (5h)") {
                            Text("\(Int((g5.remainingFraction * 100).rounded()))% left" + (g5.resetTime.map { " · resets in \(ProviderUsageMonitor.shortCountdown($0))" } ?? ""))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let gw = q.geminiWeekly {
                        LabeledContent("Antigravity Gemini (Weekly)") {
                            Text("\(Int((gw.remainingFraction * 100).rounded()))% left")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let tp = q.thirdParty5h {
                        LabeledContent("Antigravity Claude / GPT (5h)") {
                            Text("\(Int((tp.remainingFraction * 100).rounded()))% left")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Picker("Claude plan (local 5h estimate)", selection: $claudePlan) {
                    ForEach(ClaudePlanTier.allCases) { tier in Text(tier.title).tag(tier.rawValue) }
                }
                .onChange(of: claudePlan) { _, _ in ProviderUsageMonitor.shared.scanNow() }
                TextField("Ollama server URL", text: $ollamaURL)
                    .textFieldStyle(.roundedBorder)
            } header: { Text("AI Usage Limits") } footer: {
                Text("Antigravity remaining limits are read live via `agy usage --json`. For Claude and ChatGPT web plans, sign in inside the Sync window and click Sync to Notch.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Coding Agent & Build Monitor") {
                Toggle("Show AI Dock tab & monitor activity", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        if !on, IslandModel.shared.tab == .agents { IslandModel.shared.tab = .media }
                        m.syncSettings()
                    }
                Toggle("Watch Antigravity, Gemini CLI, Codex, Aider & Claude processes", isOn: $watchCLI)
                    .disabled(!enabled)
                    .onChange(of: watchCLI) { _, _ in m.syncSettings() }
                Toggle("Watch long-running terminal builds & tests", isOn: $watchBuilds)
                    .disabled(!enabled)
                    .onChange(of: watchBuilds) { _, _ in m.syncSettings() }
                if watchBuilds && enabled {
                    Picker("Show build after running", selection: $buildThreshold) {
                        Text("5 seconds").tag(5.0)
                        Text("10 seconds").tag(10.0)
                        Text("20 seconds").tag(20.0)
                        Text("30 seconds").tag(30.0)
                    }
                }
            }

            Section {
                Toggle("Local hook listener (127.0.0.1:\(AgentMonitor.hookPort))", isOn: $claudeHooks)
                    .disabled(!enabled)
                    .onChange(of: claudeHooks) { _, _ in m.syncSettings() }
                Toggle("Expand notch automatically when Claude approval is needed", isOn: $autoExpand)
                    .disabled(!enabled || !claudeHooks)
                LabeledContent("Listener") {
                    Label(m.hookServerRunning ? "Listening on loopback" : "Stopped", systemImage: m.hookServerRunning ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(m.hookServerRunning ? .green : .secondary)
                }
                LabeledContent("Antigravity live hooks") {
                    HStack(spacing: 8) {
                        if m.antigravityHooksInstalled {
                            Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Uninstall") { m.uninstallAntigravityHooks() }
                        } else {
                            Button("Connect Antigravity Hooks") { m.installAntigravityHooks() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                LabeledContent("Claude Code settings") {
                    HStack(spacing: 8) {
                        if m.claudeHooksInstalled {
                            Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Button("Uninstall") { m.uninstallClaudeHooks() }
                        } else {
                            Button("Install Claude Code Hooks") { m.installClaudeHooks() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                if !m.hookInstallStatus.isEmpty {
                    Text(m.hookInstallStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Live Agent Hooks & Approvals") } footer: {
                Text("Non-blocking hooks (~/.gemini/config/hooks.json and ~/.claude/settings.json) stream live status and ✓ Done completion pings straight to NotchFlow.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Custom Terminal Scripts") {
                Text("notchflow://agent?id=deploy&name=Deploy&status=Building…  ·  notchflow://agent?id=deploy&name=Deploy&status=Done&done=1")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }

            Section("Drop-to-Convert") {
                Picker("Save converted files to", selection: $convertOutput) {
                    Text("Same folder as original").tag("beside")
                    Text("Downloads").tag("downloads")
                }
                Text("100% offline using macOS native ImageIO, PDFKit, AVFoundation and zip.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { m.checkClaudeHooksInstalled(); m.checkAntigravityHooksInstalled() }
    }
}
