import AVFoundation
import CoreAudio

/// Which microphone dictation records from.
///
/// A Bluetooth headset plays good stereo or carries its microphone, not both: opening its mic
/// switches it to the call profile, and everything playing drops to phone quality until the
/// mic closes. So when the system input is a Bluetooth device, dictation records from the
/// Mac's built-in microphone and the headset keeps its listening profile. Any other input
/// (built-in, USB, wired) is used as chosen in System Settings.
///
/// Dictation alone is not enough: macOS makes a headset the system input the moment it
/// connects, and anything listening to the system input (Siri's listener, a browser tab)
/// opens its mic at once. So `guardSystemInput` moves the system input to the built-in mic
/// whenever it lands on a Bluetooth device.
enum Microphone {

    /// Moves the system input off a Bluetooth headset now and every time it changes.
    static func guardSystemInput() {
        moveInputOffHeadset()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            moveInputOffHeadset()
        }
    }

    private static func moveInputOffHeadset() {
        guard let system = defaultInput(), isBluetooth(system), var builtIn = builtInMic() else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                                UInt32(MemoryLayout<AudioDeviceID>.size), &builtIn)
        Log.write(status == noErr
                  ? "system input moved from \(name(system)) to \(name(builtIn)), sparing the Bluetooth headset"
                  : "could not move system input off \(name(system)): \(status)")
    }

    struct Choice: Equatable {
        let device: AudioDeviceID
        /// True when the built-in mic stands in for a Bluetooth system input.
        let sparesHeadset: Bool
    }

    /// The device for the next dictation, or nil when Core Audio cannot be read.
    static func choice() -> Choice? {
        guard let system = defaultInput() else { return nil }
        if isBluetooth(system), let builtIn = builtInMic() {
            return Choice(device: builtIn, sparesHeadset: true)
        }
        return Choice(device: system, sparesHeadset: false)
    }

    /// The format the device's first input stream delivers to an IOProc.
    static func inputFormat(_ device: AudioDeviceID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamID>.size)
        var stream = AudioStreamID(0)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &stream) == noErr, stream != 0 else { return nil }
        address.mSelector = kAudioStreamPropertyVirtualFormat
        address.mScope = kAudioObjectPropertyScopeGlobal
        var format = AudioStreamBasicDescription()
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        return AudioObjectGetPropertyData(stream, &address, 0, nil, &size, &format) == noErr ? format : nil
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

    private static func builtInMic() -> AudioDeviceID? {
        devices().first(where: { isBuiltIn($0) && hasInput($0) })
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

/// Audio from one device through its own IOProc. Nothing else is opened: an audio engine's
/// input attaches to the system input the moment it exists, which switched a Bluetooth
/// headset to its call profile before any other device could be chosen.
final class MicStream {

    private var device = AudioDeviceID(0)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "voice.mic", qos: .userInteractive)

    /// Starts `device` and hands each buffer to `onBuffer`, in the device's own format.
    func start(_ device: AudioDeviceID, onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws -> AVAudioFormat {
        stop()
        let name = Microphone.name(device)
        guard var description = Microphone.inputFormat(device), description.mBytesPerFrame > 0,
              let format = AVAudioFormat(streamDescription: &description), format.sampleRate > 0
        else { throw Dictation.Failure(description: "no input format for \(name)") }
        let bytesPerFrame = description.mBytesPerFrame

        var id: AudioDeviceIOProcID?
        let made = AudioDeviceCreateIOProcIDWithBlock(&id, device, queue) { _, input, _, _, _ in
            let incoming = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let first = incoming.first, first.mDataByteSize > 0 else { return }
            let frames = first.mDataByteSize / bytesPerFrame
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            buffer.frameLength = frames
            let outgoing = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            for i in 0..<min(incoming.count, outgoing.count) {
                guard let from = incoming[i].mData, let to = outgoing[i].mData else { continue }
                memcpy(to, from, Int(min(incoming[i].mDataByteSize, outgoing[i].mDataByteSize)))
            }
            onBuffer(buffer)
        }
        guard made == noErr, let id else { throw Dictation.Failure(description: "could not open \(name): \(made)") }
        let started = AudioDeviceStart(device, id)
        guard started == noErr else {
            AudioDeviceDestroyIOProcID(device, id)
            throw Dictation.Failure(description: "could not start \(name): \(started)")
        }
        self.device = device
        self.proc = id
        return format
    }

    func stop() {
        guard let proc else { return }
        AudioDeviceStop(device, proc)
        AudioDeviceDestroyIOProcID(device, proc)
        self.proc = nil
    }
}
