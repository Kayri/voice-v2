import AVFoundation
import CoreAudio

/// Which microphone dictation records from.
///
/// A Bluetooth headset plays good stereo or carries its microphone, not both: opening its mic
/// switches it to the call profile, and everything playing drops to phone quality until the
/// mic closes. So when the system input is a Bluetooth device, dictation records from the
/// Mac's built-in microphone and the headset keeps its listening profile. Any other input
/// (built-in, USB, wired) is used as chosen in System Settings.
enum Microphone {

    struct Choice: Equatable {
        let device: AudioDeviceID
        /// True when the built-in mic stands in for a Bluetooth system input.
        let sparesHeadset: Bool
    }

    /// The device for the next dictation, or nil when Core Audio cannot be read.
    static func choice() -> Choice? {
        guard let system = defaultInput() else { return nil }
        if isBluetooth(system), let builtIn = devices().first(where: { isBuiltIn($0) && hasInput($0) }) {
            return Choice(device: builtIn, sparesHeadset: true)
        }
        return Choice(device: system, sparesHeadset: false)
    }

    /// Points an input unit at `device`. Call before anything reads the node's format.
    static func select(_ device: AudioDeviceID, on unit: AudioUnit) -> Bool {
        var id = device
        return AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                    &id, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr
    }

    static func name(_ device: AudioDeviceID) -> String {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue() else { return "device \(device)" }
        return value as String
    }

    // MARK: Core Audio reads

    private static func defaultInput() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        return read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &id) && id != 0
            ? id : nil
    }

    private static func devices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32? {
        var kind: UInt32 = 0
        return read(device, kAudioDevicePropertyTransportType, &kind) ? kind : nil
    }

    private static func isBluetooth(_ device: AudioDeviceID) -> Bool {
        let kind = transport(device)
        return kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func isBuiltIn(_ device: AudioDeviceID) -> Bool {
        transport(device) == kAudioDeviceTransportTypeBuiltIn
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    /// A UInt32 property: a device id or a transport type.
    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ value: inout UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}
