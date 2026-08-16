import ApplicationServices
import AppKit
import Foundation

/// Controls NetEase Music's playback.
///
/// NetEase Music 3.x is a CEF/Chromium app with **no** native play/pause menu
/// item and no AppleScript support, so the old "press a Controls > Pause menu
/// item" approach can never work. Instead we drive the play/pause button that
/// lives in the web layer, reached through the accessibility tree once Chromium
/// is asked to expose it (see `AXDump.enableWebAccessibility`).
final class NeteaseController {
    static let bundleIdentifier = "com.netease.163music"

    enum PlaybackState: String {
        case playing = "正在播放"
        case paused = "已暂停"
        case notRunning = "未运行"
        case unavailable = "无法读取"
    }

    /// A control whose accessible name is one of these means NetEase is currently
    /// PLAYING (pressing it pauses). Chromium names a toggle button after the
    /// action it performs.
    private let pauseLabels = ["暂停", "暂停播放", "Pause", "Pause Playback"]
    /// …and one of these means NetEase is currently PAUSED (pressing it resumes).
    private let playLabels = ["播放", "继续播放", "继续", "Play", "Resume", "Play Playback"]

    var accessibilityTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
    }

    func playbackState() -> PlaybackState {
        guard runningApplication != nil else { return .notRunning }
        guard accessibilityTrusted else { return .unavailable }
        guard let button = findTransportButton() else { return .unavailable }
        return button.isPlaying ? .playing : .paused
    }

    @discardableResult
    func pauseIfPlaying() -> Bool {
        guard accessibilityTrusted, runningApplication != nil else { return false }
        guard let button = findTransportButton(), button.isPlaying else { return false }
        return press(button.element)
    }

    @discardableResult
    func resumeIfPaused() -> Bool {
        guard accessibilityTrusted, runningApplication != nil else { return false }
        guard let button = findTransportButton(), !button.isPlaying else { return false }
        return press(button.element)
    }

    // MARK: - Internals

    private var runningApplication: NSRunningApplication? {
        NSRunningApplication.runningApplications(
            withBundleIdentifier: Self.bundleIdentifier
        ).first
    }

    private struct TransportButton {
        var element: AXUIElement
        var label: String
        var isPlaying: Bool
    }

    /// Find the player-bar play/pause toggle in NetEase's web UI.
    private func findTransportButton() -> TransportButton? {
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.bundleIdentifier).first else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        // Idempotent: make sure Chromium keeps exposing its web AX tree.
        AXDump.enableWebAccessibility(appElement)

        var best: TransportButton?
        var bestScore = Int.min
        var visited = 0

        func consider(_ element: AXUIElement, label: String, isPlaying: Bool, depth: Int) {
            // Prefer an exact, short label (the transport button is literally
            // "播放"/"暂停"), and prefer deeper nodes (the player bar sits deep in
            // the web view) over shallow window chrome.
            var score = 0
            if pauseLabels.contains(label) || playLabels.contains(label) { score += 100 }
            score += min(depth, 30)
            if label.count > 4 { score -= 50 }
            if score > bestScore {
                bestScore = score
                best = TransportButton(element: element, label: label, isPlaying: isPlaying)
            }
        }

        func walk(_ element: AXUIElement, depth: Int) {
            if visited >= 8000 || depth > 40 { return }
            visited += 1

            if AXDump.actions(element).contains("AXPress") {
                let title = AXDump.string(element, kAXTitleAttribute as String)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let desc = AXDump.string(element, kAXDescriptionAttribute as String)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                for label in [title, desc] where !label.isEmpty {
                    if pauseLabels.contains(label) {
                        consider(element, label: label, isPlaying: true, depth: depth)
                    } else if playLabels.contains(label) {
                        consider(element, label: label, isPlaying: false, depth: depth)
                    }
                }
            }
            for child in AXDump.children(element) {
                walk(child, depth: depth + 1)
            }
        }

        walk(appElement, depth: 0)
        return best
    }

    private func press(_ element: AXUIElement) -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
}
