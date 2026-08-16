import CoreAudio
import Foundation

enum FocusError: LocalizedError {
    case coreAudio(String, OSStatus)
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .coreAudio(operation, status):
            return "\(operation)失败（Core Audio \(status)）"
        case let .message(message):
            return message
        }
    }
}

extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    var isValid: Bool { self != .unknown }

    static func processObjectIDs() throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(.system, &address, 0, nil, &size)
        guard status == noErr else {
            throw FocusError.coreAudio("读取音频进程列表", status)
        }

        var values = [AudioObjectID](
            repeating: .unknown,
            count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        status = AudioObjectGetPropertyData(.system, &address, 0, nil, &size, &values)
        guard status == noErr else {
            throw FocusError.coreAudio("读取音频进程列表", status)
        }
        return values
    }

    static func defaultSystemOutputDevice() throws -> AudioDeviceID {
        try AudioObjectID.system.read(
            kAudioHardwarePropertyDefaultSystemOutputDevice,
            defaultValue: AudioDeviceID.unknown
        )
    }

    func processBundleID() -> String? {
        guard let value: CFString = try? read(
            kAudioProcessPropertyBundleID,
            defaultValue: "" as CFString
        ) else { return nil }
        let string = value as String
        return string.isEmpty ? nil : string
    }

    func deviceUID() throws -> String {
        let value: CFString = try read(
            kAudioDevicePropertyDeviceUID,
            defaultValue: "" as CFString
        )
        return value as String
    }

    func tapFormat() throws -> AudioStreamBasicDescription {
        try read(kAudioTapPropertyFormat, defaultValue: AudioStreamBasicDescription())
    }

    func read<T>(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        defaultValue: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: element
        )
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, pointer)
        }
        guard status == noErr else {
            throw FocusError.coreAudio("读取属性 \(selector)", status)
        }
        return value
    }
}
