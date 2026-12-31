// Telling a notification from everything else Notification Center draws. Widgets on the desktop
// belong to the same app, and their text changes all day. Also supports dismissing the right-side
// macOS banner via standard Accessibility actions once captured into the notch.

import AppKit
import ApplicationServices

protocol BannerNode {
    var role: String { get }
    var subrole: String { get }
    var identifier: String { get }
    var label: String { get }
    var value: String { get }
    var children: [Self] { get }
}

struct AXNode: BannerNode {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
    private func raw(_ key: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(element, key as CFString, &v) == .success ? v : nil }
    private func text(_ key: String) -> String { raw(key) as? String ?? "" }
    func kids(_ key: String) -> [AXNode] { (raw(key) as? [AXUIElement] ?? []).map(AXNode.init) }
    var role: String { text(kAXRoleAttribute) }
    var subrole: String { text(kAXSubroleAttribute) }
    var identifier: String { text(kAXIdentifierAttribute) }
    var label: String { text(kAXDescriptionAttribute) }
    var value: String { text(kAXValueAttribute) }
    var title: String { text(kAXTitleAttribute) }
    var children: [AXNode] { kids(kAXChildrenAttribute) }

    /// Dismisses a macOS Notification Center banner cleanly via its own Accessibility Close/Cancel action
    /// (never invokes AXPress on the banner body, so it will never launch or focus the source app).
    @discardableResult
    func dismissBanner() -> Bool {
        var namesRef: CFArray?
        if AXUIElementCopyActionNames(element, &namesRef) == .success,
           let names = namesRef as? [String] {
            // 1. Prefer explicit Close / Clear / Dismiss custom actions or AXCancel.
            for action in names {
                if action == kAXCancelAction as String {
                    if AXUIElementPerformAction(element, action as CFString) == .success { return true }
                }
                let low = action.lowercased()
                if low.contains("name:close") || low.contains("name:clear") || low.contains("name:dismiss") {
                    if AXUIElementPerformAction(element, action as CFString) == .success { return true }
                }
                var descRef: CFString?
                if AXUIElementCopyActionDescription(element, action as CFString, &descRef) == .success,
                   let desc = (descRef as String?)?.lowercased(),
                   desc == "close" || desc == "clear" || desc == "dismiss" || desc.hasPrefix("close ") || desc.hasPrefix("clear ") {
                    if AXUIElementPerformAction(element, action as CFString) == .success { return true }
                }
            }
        }
        // 2. Fallback: look for an explicit Close button inside the banner.
        return pressCloseButton(in: self, depth: 0)
    }

    private func pressCloseButton(in node: AXNode, depth: Int) -> Bool {
        guard depth < 4 else { return false }
        for child in node.children.prefix(12) {
            if child.role == kAXButtonRole {
                let sub = child.subrole.lowercased()
                let desc = child.label.lowercased()
                let tit = child.title.lowercased()
                if sub == "axclosebutton" || desc == "close" || tit == "close" || desc == "clear" {
                    if AXUIElementPerformAction(child.element, kAXPressAction as CFString) == .success { return true }
                }
            }
            if pressCloseButton(in: child, depth: depth + 1) { return true }
        }
        return false
    }
}

struct CapturedBanner {
    var banner: Banner
    var node: AXNode
}

struct Banner: Equatable {
    /// macOS gives each notification its own. Empty when it doesn't.
    var id = ""
    var app = ""
    /// What the banner shows, and nothing more: with previews hidden, that's all there is.
    var lines: [String] = []

    static func all<N: BannerNode>(in window: N) -> [Banner] {
        var found: [Banner] = [], visited = 0
        func texts(_ n: N, _ depth: Int, _ out: inout [String]) {
            guard depth < 8, visited < 160 else { return }; visited += 1
            if n.role == kAXStaticTextRole { let v = n.value; if !v.isEmpty, !out.contains(v) { out.append(String(v.prefix(240))) }; return }
            for child in n.children.prefix(20) { texts(child, depth + 1, &out) }
        }
        func walk(_ n: N, _ depth: Int) {
            guard depth < 10, visited < 160 else { return }; visited += 1
            let id = n.identifier
            if id.hasPrefix("widget") { return }
            if n.subrole.hasPrefix("AXNotificationCenter") {
                var b = Banner(id: id)
                b.app = n.label.components(separatedBy: ", ").first ?? ""
                texts(n, 0, &b.lines)
                if !b.lines.isEmpty { found.append(b) }
                return
            }
            for child in n.children.prefix(20) { walk(child, depth + 1) }
        }
        walk(window, 0)
        return found
    }

    /// Reads visible banners alongside their AXNode references so fresh banners can be dismissed right away.
    static func allCaptured(in window: AXNode) -> [CapturedBanner] {
        var found: [CapturedBanner] = [], visited = 0
        func texts(_ n: AXNode, _ depth: Int, _ out: inout [String]) {
            guard depth < 8, visited < 160 else { return }; visited += 1
            if n.role == kAXStaticTextRole { let v = n.value; if !v.isEmpty, !out.contains(v) { out.append(String(v.prefix(240))) }; return }
            for child in n.children.prefix(20) { texts(child, depth + 1, &out) }
        }
        func walk(_ n: AXNode, _ depth: Int) {
            guard depth < 10, visited < 160 else { return }; visited += 1
            let id = n.identifier
            if id.hasPrefix("widget") { return }
            if n.subrole.hasPrefix("AXNotificationCenter") {
                var b = Banner(id: id)
                b.app = n.label.components(separatedBy: ", ").first ?? ""
                texts(n, 0, &b.lines)
                if !b.lines.isEmpty { found.append(CapturedBanner(banner: b, node: n)) }
                return
            }
            for child in n.children.prefix(20) { walk(child, depth + 1) }
        }
        walk(window, 0)
        return found
    }
}

/// Announces each notification once, however long it stays on screen.
struct BannerMemory {
    private var seen: [String] = [], onScreen: Set<String> = []

    mutating func fresh(_ now: [Banner]) -> [Banner] {
        var new: [Banner] = [], here: Set<String> = []
        for b in now {
            let key = b.id.isEmpty ? b.app + "|" + b.lines.joined(separator: "|") : b.id
            here.insert(key)
            if onScreen.contains(key) || (!b.id.isEmpty && seen.contains(key)) { continue }
            if !b.id.isEmpty { seen.append(key) }
            new.append(b)
        }
        onScreen = here
        if seen.count > 400 { seen.removeFirst(seen.count - 400) }
        // Opening Notification Center brings up everything that piled up. None of that is news.
        return new.count > 3 ? [] : new
    }
}
