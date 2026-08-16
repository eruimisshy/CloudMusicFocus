import AppKit
import Darwin
import Foundation
import ServiceManagement

/// Launch-at-login via the modern SMAppService API (macOS 13+).
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return true
        } catch {
            fputs("login-item error: \(error.localizedDescription)\n", stderr)
            return false
        }
    }
}

@main
struct CloudMusicFocusMain {
    static func main() {
        if CommandLine.arguments.contains("--diagnose") {
            let coordinator = FocusCoordinator()
            print(coordinator.diagnosticText())
            return
        }

        if CommandLine.arguments.contains("--enable-login") {
            let ok = LoginItem.setEnabled(true)
            print("login-item enabled=\(LoginItem.isEnabled) ok=\(ok)")
            return
        }
        if CommandLine.arguments.contains("--disable-login") {
            let ok = LoginItem.setEnabled(false)
            print("login-item enabled=\(LoginItem.isEnabled) ok=\(ok)")
            return
        }
        if CommandLine.arguments.contains("--login-status") {
            print("login-item enabled=\(LoginItem.isEnabled)")
            return
        }

        if CommandLine.arguments.contains("--pause") {
            let n = NeteaseController()
            _ = n.requestAccessibilityPermission()
            print("before=\(n.playbackState().rawValue) pressed=\(n.pauseIfPlaying()) after=\(n.playbackState().rawValue)")
            return
        }
        if CommandLine.arguments.contains("--resume") {
            let n = NeteaseController()
            _ = n.requestAccessibilityPermission()
            print("before=\(n.playbackState().rawValue) pressed=\(n.resumeIfPaused()) after=\(n.playbackState().rawValue)")
            return
        }

        if CommandLine.arguments.contains("--dump-ax") {
            _ = NeteaseController().requestAccessibilityPermission()
            let report = AXDump.report(
                bundleID: NeteaseController.bundleIdentifier,
                keywords: AXDump.playbackKeywords
            )
            print(report)
            return
        }

        if CommandLine.arguments.contains("--test-monitor") {
            let monitor = SystemAudioMonitor()
            monitor.onActivityChanged = { active in
                print("audio-active=\(active)")
            }
            do {
                try monitor.start()
                print("monitor-started")
                RunLoop.current.run(until: Date().addingTimeInterval(4))
                monitor.stop()
                print("monitor-stopped")
            } catch {
                fputs("monitor-error: \(error.localizedDescription)\n", stderr)
                Darwin.exit(1)
            }
            return
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let coordinator = FocusCoordinator()
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "waveform.circle",
            accessibilityDescription: "网易云音频焦点"
        )
        statusItem.button?.image?.isTemplate = true
        menu.delegate = self
        statusItem.menu = menu

        coordinator.onStatusChanged = { [weak self] status in
            self?.updateIcon(for: status)
        }
        coordinator.start()
    }

    @discardableResult
    private func exportAXDump(announce: Bool) -> URL? {
        let report = AXDump.report(
            bundleID: NeteaseController.bundleIdentifier,
            keywords: AXDump.playbackKeywords
        )
        // /tmp is writable without a Documents/Desktop TCC prompt.
        let fileURL = URL(fileURLWithPath: "/tmp/netease-ax-dump.txt")
        try? report.write(to: fileURL, atomically: true, encoding: .utf8)
        if announce {
            let alert = NSAlert()
            alert.messageText = "已导出网易云控件诊断"
            alert.informativeText = "文件：\(fileURL.path)"
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
        return fileURL
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let status = NSMenuItem(title: coordinator.status.label, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        let enabled = NSMenuItem(
            title: "启用自动暂停",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        enabled.target = self
        enabled.state = coordinator.enabled ? .on : .off
        menu.addItem(enabled)

        let login = NSMenuItem(title: "开机自启", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(login)

        let restart = NSMenuItem(title: "重新启动监听", action: #selector(restart), keyEquivalent: "r")
        restart.target = self
        restart.isEnabled = coordinator.enabled
        menu.addItem(restart)

        let diagnostics = NSMenuItem(title: "诊断信息…", action: #selector(showDiagnostics), keyEquivalent: "")
        diagnostics.target = self
        menu.addItem(diagnostics)

        let dump = NSMenuItem(title: "导出网易云控件诊断…", action: #selector(exportDump), keyEquivalent: "")
        dump.target = self
        menu.addItem(dump)
        menu.addItem(.separator())

        let accessibility = NSMenuItem(
            title: "打开辅助功能权限设置",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        accessibility.target = self
        menu.addItem(accessibility)

        let audioPermission = NSMenuItem(
            title: "打开系统音频录制设置",
            action: #selector(openAudioCaptureSettings),
            keyEquivalent: ""
        )
        audioPermission.target = self
        menu.addItem(audioPermission)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        coordinator.enabled ? coordinator.stop() : coordinator.start()
    }

    @objc private func toggleLoginItem() {
        LoginItem.setEnabled(!LoginItem.isEnabled)
    }

    @objc private func restart() {
        coordinator.restart()
    }

    @objc private func exportDump() {
        exportAXDump(announce: true)
    }

    @objc private func showDiagnostics() {
        coordinator.refreshPermissions()
        let alert = NSAlert()
        alert.messageText = "网易云音频焦点"
        alert.informativeText = coordinator.diagnosticText()
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func openAccessibilitySettings() {
        openSettings("Privacy_Accessibility")
    }

    @objc private func openAudioCaptureSettings() {
        openSettings("Privacy_ScreenCapture")
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func openSettings(_ anchor: String) {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func updateIcon(for status: FocusCoordinator.Status) {
        let symbol: String
        switch status {
        case .monitoring: symbol = "waveform.circle.fill"
        case .otherAudioActive: symbol = "pause.circle.fill"
        case .permissionNeeded, .error: symbol = "exclamationmark.circle.fill"
        case .stopped: symbol = "waveform.circle"
        }
        statusItem.button?.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: status.label
        )
        statusItem.button?.image?.isTemplate = true
    }
}
