import ApplicationServices
import AppKit
import Foundation

/// Utilities for inspecting NetEase Music's accessibility tree.
///
/// NetEase Music 3.x is a CEF/Chromium app: its playback controls live in the
/// web layer, not in the native menu bar. Chromium only exposes its web
/// accessibility tree once an assistive client asks for it, which we trigger by
/// setting `AXManualAccessibility` / `AXEnhancedUserInterface` on the app element.
enum AXDump {
    struct Node {
        var depth: Int
        var role: String
        var subrole: String
        var roleDesc: String
        var title: String
        var desc: String
        var value: String
        var identifier: String
        var help: String
        var actions: [String]
        var path: String
    }

    // MARK: - Attribute helpers

    static func copyValue(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func string(_ el: AXUIElement, _ name: String) -> String {
        guard let value = copyValue(el, name) else { return "" }
        let typeID = CFGetTypeID(value)
        if typeID == CFStringGetTypeID() {
            return (value as! CFString) as String
        }
        if typeID == CFBooleanGetTypeID() {
            return CFBooleanGetValue((value as! CFBoolean)) ? "true" : "false"
        }
        if typeID == CFNumberGetTypeID() {
            return "\(value)"
        }
        if typeID == AXValueGetTypeID() {
            return "<AXValue>"
        }
        return ""
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        guard let value = copyValue(el, kAXChildrenAttribute as String),
              CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        let array = unsafeBitCast(value, to: CFArray.self)
        return (0..<CFArrayGetCount(array)).compactMap { index in
            guard let pointer = CFArrayGetValueAtIndex(array, index) else { return nil }
            let child = unsafeBitCast(pointer, to: AXUIElement.self)
            return CFGetTypeID(child) == AXUIElementGetTypeID() ? child : nil
        }
    }

    static func actions(_ el: AXUIElement) -> [String] {
        var value: CFArray?
        guard AXUIElementCopyActionNames(el, &value) == .success,
              let value = value as? [String] else { return [] }
        return value
    }

    // MARK: - Forcing web accessibility

    static func enableWebAccessibility(_ appElement: AXUIElement) {
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    static func appElement(forBundleID bundleID: String) -> AXUIElement? {
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        return AXUIElementCreateApplication(app.processIdentifier)
    }

    // MARK: - Walking

    /// Walk the whole tree, returning nodes that look "interesting": anything
    /// that can be pressed, or whose text mentions playback words.
    static func interestingNodes(
        under root: AXUIElement,
        keywords: [String],
        maxNodes: Int = 8000,
        maxDepth: Int = 40
    ) -> [Node] {
        var result: [Node] = []
        var visited = 0

        func walk(_ el: AXUIElement, depth: Int, path: String) {
            if visited >= maxNodes || depth > maxDepth { return }
            visited += 1

            let role = string(el, kAXRoleAttribute as String)
            let subrole = string(el, kAXSubroleAttribute as String)
            let title = string(el, kAXTitleAttribute as String)
            let desc = string(el, kAXDescriptionAttribute as String)
            let value = string(el, kAXValueAttribute as String)
            let ident = string(el, kAXIdentifierAttribute as String)
            let help = string(el, kAXHelpAttribute as String)
            let roleDesc = string(el, kAXRoleDescriptionAttribute as String)
            let acts = actions(el)

            let haystack = [title, desc, value, ident, help, roleDesc].joined(separator: " ")
            let mentionsKeyword = keywords.contains { !$0.isEmpty && haystack.localizedCaseInsensitiveContains($0) }
            let pressable = acts.contains("AXPress")
            let buttonish = ["AXButton", "AXCheckBox", "AXRadioButton", "AXMenuButton",
                             "AXToggle", "AXPopUpButton"].contains(role)

            if mentionsKeyword || (pressable && (buttonish || !title.isEmpty || !desc.isEmpty)) {
                result.append(Node(
                    depth: depth, role: role, subrole: subrole, roleDesc: roleDesc,
                    title: title, desc: desc, value: value, identifier: ident,
                    help: help, actions: acts, path: path
                ))
            }

            let childPath = path.isEmpty ? role : "\(path)>\(role)"
            for child in children(el) {
                walk(child, depth: depth + 1, path: childPath)
            }
        }

        walk(root, depth: 0, path: "")
        return result
    }

    // MARK: - Formatting

    static func report(bundleID: String, keywords: [String]) -> String {
        var lines: [String] = []
        lines.append("=== NetEase AX dump @ \(bundleID) ===")

        guard AXIsProcessTrusted() else {
            lines.append("辅助功能未授权（AXIsProcessTrusted=false）——无法读取控件树。")
            return lines.joined(separator: "\n")
        }
        guard let app = appElement(forBundleID: bundleID) else {
            lines.append("网易云未运行，无法读取控件树。")
            return lines.joined(separator: "\n")
        }

        enableWebAccessibility(app)
        // Give Chromium a moment to build its web AX tree after we asked for it.
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        let windows = children(app).filter { string($0, kAXRoleAttribute as String) == "AXWindow" }
        lines.append("顶层子节点数：\(children(app).count)，窗口数：\(windows.count)")

        let nodes = interestingNodes(under: app, keywords: keywords)
        lines.append("命中控件数：\(nodes.count)（关键词：\(keywords.joined(separator: ",")))")
        lines.append("")

        for node in nodes {
            let indent = String(repeating: "  ", count: min(node.depth, 12))
            var parts: [String] = []
            parts.append("\(indent)[d\(node.depth)] \(node.role)")
            if !node.subrole.isEmpty { parts.append("/\(node.subrole)") }
            if !node.roleDesc.isEmpty { parts.append("(\(node.roleDesc))") }
            if !node.title.isEmpty { parts.append("title=「\(node.title)」") }
            if !node.desc.isEmpty { parts.append("desc=「\(node.desc)」") }
            if !node.value.isEmpty { parts.append("val=「\(node.value)」") }
            if !node.identifier.isEmpty { parts.append("id=「\(node.identifier)」") }
            if !node.help.isEmpty { parts.append("help=「\(node.help)」") }
            if !node.actions.isEmpty { parts.append("acts=\(node.actions)") }
            parts.append("path=\(node.path)")
            lines.append(parts.joined(separator: " "))
        }

        return lines.joined(separator: "\n")
    }

    /// Default playback-related keywords used for both dumping and control.
    static let playbackKeywords = [
        "播放", "暂停", "继续", "上一", "下一", "Play", "Pause", "Resume",
        "Next", "Previous", "继续播放", "暂停播放"
    ]
}
