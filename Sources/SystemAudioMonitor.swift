import CoreAudio
import Foundation
import OSLog

final class SystemAudioMonitor {
    struct Configuration {
        var rmsThreshold: Double = 0.003
        // Require this much *continuous* other-audio before pausing, so short
        // transients (notification dings, the screenshot shutter, UI clicks)
        // are ignored while real content (videos) still triggers a pause.
        var attackDuration: TimeInterval = 1.2
        // …but wait this long after it goes quiet before resuming, so natural
        // speech pauses inside a video don't make NetEase blip back on. The cost
        // is that NetEase takes this long to resume after you actually stop.
        var releaseDuration: TimeInterval = 3.0
    }

    private let logger = Logger(subsystem: "io.codex.CloudMusicFocus", category: "AudioMonitor")
    private let queue = DispatchQueue(label: "io.codex.CloudMusicFocus.audio", qos: .userInitiated)
    private let configuration: Configuration

    private var tapID: AudioObjectID = .unknown
    private var aggregateDeviceID: AudioObjectID = .unknown
    private var deviceProcID: AudioDeviceIOProcID?
    private var sampleRate = 48_000.0
    private var bytesPerFrame = 8
    private var isFloat32 = false

    private var activeDuration: TimeInterval = 0
    private var silentDuration: TimeInterval = 0
    private var activityState = false
    private var lastActivityTick: TimeInterval = 0

    // Debug instrumentation (writes to /tmp/cmf_audio.log) so we can see the
    // real RMS the running .app observes, in its own TCC context. Off in release.
    static let debugLogEnabled = false
    private var debugAccum: TimeInterval = 0
    private var debugPeak: Double = 0
    private var debugBuffers = 0
    private func debugLog(_ message: String) {
        guard Self.debugLogEnabled else { return }
        let line = "[\(ProcessInfo.processInfo.systemUptime)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/cmf_audio.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    var onActivityChanged: ((Bool) -> Void)?
    var onError: ((String) -> Void)?

    init(configuration: Configuration = .init()) {
        self.configuration = configuration
    }

    func start() throws {
        stop()

        let legacyExclusions = try AudioObjectID.processObjectIDs().filter {
            $0.processBundleID() == NeteaseController.bundleIdentifier
        }

        let tapDescription = CATapDescription(
            stereoGlobalTapButExcludeProcesses: legacyExclusions
        )
        tapDescription.uuid = UUID()
        tapDescription.name = "CloudMusicFocus-SystemAudio"
        tapDescription.muteBehavior = .unmuted
        tapDescription.isPrivate = true

        // macOS 26+ can preserve exclusions by bundle ID across app restarts.
        if #available(macOS 26.0, *) {
            tapDescription.bundleIDs = [NeteaseController.bundleIdentifier]
            tapDescription.isProcessRestoreEnabled = true
        }

        var newTapID: AudioObjectID = .unknown
        var status = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard status == noErr else {
            throw FocusError.coreAudio("创建系统音频监听", status)
        }
        tapID = newTapID

        do {
            let format = try tapID.tapFormat()
            sampleRate = format.mSampleRate
            bytesPerFrame = max(1, Int(format.mBytesPerFrame))
            isFloat32 = format.mFormatID == kAudioFormatLinearPCM
                && format.mBitsPerChannel == 32
                && (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            guard isFloat32 else {
                throw FocusError.message("系统音频格式不是 Float32 PCM，无法安全分析")
            }

            let outputDevice = try AudioObjectID.defaultSystemOutputDevice()
            let outputUID = try outputDevice.deviceUID()
            let aggregateUID = "io.codex.CloudMusicFocus.\(UUID().uuidString)"
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "CloudMusicFocus Private Tap",
                kAudioAggregateDeviceUIDKey: aggregateUID,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputUID]
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: tapDescription.uuid.uuidString
                    ]
                ]
            ]

            var newAggregateID: AudioObjectID = .unknown
            status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &newAggregateID)
            guard status == noErr else {
                throw FocusError.coreAudio("创建私有监听设备", status)
            }
            aggregateDeviceID = newAggregateID

            let ioBlock: AudioDeviceIOBlock = { [weak self] _, inputData, _, _, _ in
                self?.consume(inputData)
            }
            status = AudioDeviceCreateIOProcIDWithBlock(
                &deviceProcID,
                aggregateDeviceID,
                queue,
                ioBlock
            )
            guard status == noErr else {
                throw FocusError.coreAudio("创建音频回调", status)
            }

            status = AudioDeviceStart(aggregateDeviceID, deviceProcID)
            guard status == noErr else {
                throw FocusError.coreAudio("启动系统音频监听", status)
            }
            logger.info("System audio monitor started")
            debugLog("MONITOR STARTED sampleRate=\(sampleRate) bytesPerFrame=\(bytesPerFrame) float32=\(isFloat32) excluded=\(legacyExclusions.count)")
        } catch {
            debugLog("MONITOR START FAILED: \(error.localizedDescription)")
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateDeviceID.isValid {
            _ = AudioDeviceStop(aggregateDeviceID, deviceProcID)
            if let deviceProcID {
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID)
                self.deviceProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = .unknown
        }
        if tapID.isValid {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = .unknown
        }
        activeDuration = 0
        silentDuration = 0
        activityState = false
        lastActivityTick = 0
    }

    private func consume(_ inputData: UnsafePointer<AudioBufferList>) {
        guard isFloat32 else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: inputData)
        )

        var sumSquares = 0.0
        var sampledCount = 0
        var frameCount = 0

        for buffer in buffers {
            guard let rawData = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let samples = rawData.assumingMemoryBound(to: Float.self)
            var index = 0
            while index < count {
                let value = Double(samples[index])
                if value.isFinite {
                    sumSquares += value * value
                    sampledCount += 1
                }
                index += 4
            }
            if frameCount == 0 {
                frameCount = Int(buffer.mDataByteSize) / bytesPerFrame
            }
        }

        guard sampledCount > 0, frameCount > 0, sampleRate > 0 else { return }
        let rms = sqrt(sumSquares / Double(sampledCount))
        let duration = Double(frameCount) / sampleRate
        updateActivity(rms: rms, duration: duration)
    }

    private func updateActivity(rms: Double, duration: TimeInterval) {
        // The aggregate-device callback's frame-derived `duration` runs ~2x
        // wall-clock here, which would make attack/release timings meaningless.
        // Measure elapsed time with a monotonic clock so the configured seconds
        // are real seconds on any device. Clamp to absorb scheduling hiccups.
        let now = ProcessInfo.processInfo.systemUptime
        let delta = lastActivityTick == 0
            ? min(duration, 0.05)
            : min(max(now - lastActivityTick, 0), 0.5)
        lastActivityTick = now

        if Self.debugLogEnabled {
            debugBuffers += 1
            debugAccum += delta
            if rms > debugPeak { debugPeak = rms }
            if debugAccum >= 0.5 {
                debugLog(String(format: "peakRMS=%.5f thr=%.3f active=%@ buffers=%d",
                                debugPeak, configuration.rmsThreshold,
                                activityState ? "Y" : "N", debugBuffers))
                debugAccum = 0
                debugPeak = 0
                debugBuffers = 0
            }
        }

        if rms >= configuration.rmsThreshold {
            silentDuration = 0
            activeDuration += delta
            if !activityState, activeDuration >= configuration.attackDuration {
                activityState = true
                emitActivity(true)
            }
        } else {
            activeDuration = 0
            guard activityState else { return }
            silentDuration += delta
            if silentDuration >= configuration.releaseDuration {
                activityState = false
                silentDuration = 0
                emitActivity(false)
            }
        }
    }

    private func emitActivity(_ active: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.onActivityChanged?(active)
        }
    }

    deinit {
        stop()
    }
}
