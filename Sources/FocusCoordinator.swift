import AppKit
import CoreAudio
import Foundation
import OSLog

final class FocusCoordinator {
    enum Status: Equatable {
        case stopped
        case monitoring
        case otherAudioActive
        case permissionNeeded
        case error(String)

        var label: String {
            switch self {
            case .stopped: return "已关闭"
            case .monitoring: return "正在监听其他音频"
            case .otherAudioActive: return "其他音频播放中"
            case .permissionNeeded: return "需要辅助功能权限"
            case let .error(message): return "错误：\(message)"
            }
        }
    }

    private let logger = Logger(subsystem: "io.codex.CloudMusicFocus", category: "Coordinator")
    private let monitor = SystemAudioMonitor()
    private let netease = NeteaseController()

    private(set) var enabled = false
    private(set) var status: Status = .stopped {
        didSet { onStatusChanged?(status) }
    }
    private(set) var pausedByUs = false
    var onStatusChanged: ((Status) -> Void)?

    init() {
        monitor.onActivityChanged = { [weak self] active in
            self?.handleAudioActivity(active)
        }
        monitor.onError = { [weak self] message in
            self?.status = .error(message)
        }
    }

    func start(promptForAccessibility: Bool = true) {
        guard !enabled else { return }
        enabled = true

        if !netease.accessibilityTrusted {
            if promptForAccessibility {
                _ = netease.requestAccessibilityPermission()
            }
            status = .permissionNeeded
        } else {
            status = .monitoring
        }

        do {
            try monitor.start()
            if netease.accessibilityTrusted {
                status = .monitoring
            }
        } catch {
            enabled = false
            status = .error(error.localizedDescription)
        }
    }

    func stop() {
        monitor.stop()
        if pausedByUs {
            _ = netease.resumeIfPaused()
            pausedByUs = false
        }
        enabled = false
        status = .stopped
    }

    func restart() {
        monitor.stop()
        enabled = false
        start(promptForAccessibility: false)
    }

    func refreshPermissions() {
        if netease.accessibilityTrusted {
            if enabled { status = .monitoring }
        } else {
            status = .permissionNeeded
        }
    }

    func diagnosticText() -> String {
        let playback = netease.playbackState().rawValue
        let accessibility = netease.accessibilityTrusted ? "已授权" : "未授权"
        let audioProcesses = (try? AudioObjectID.processObjectIDs()) ?? []
        let excluded = audioProcesses.filter {
            $0.processBundleID() == NeteaseController.bundleIdentifier
        }
        return """
        状态：\(status.label)
        辅助功能：\(accessibility)
        网易云：\(playback)
        网易云音频进程：\(excluded.count)
        自动暂停标记：\(pausedByUs ? "是" : "否")
        系统：\(ProcessInfo.processInfo.operatingSystemVersionString)
        """
    }

    private func handleAudioActivity(_ active: Bool) {
        guard enabled else { return }
        guard netease.accessibilityTrusted else {
            status = .permissionNeeded
            return
        }

        if active {
            status = .otherAudioActive
            if !pausedByUs, netease.pauseIfPlaying() {
                pausedByUs = true
                logger.info("Paused Netease Music for other audio")
            }
        } else {
            if pausedByUs {
                _ = netease.resumeIfPaused()
                pausedByUs = false
                logger.info("Resumed Netease Music after other audio")
            }
            status = .monitoring
        }
    }
}
