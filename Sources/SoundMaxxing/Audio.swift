import AudioToolbox
import CoreAudio
import Foundation

/// A real output device: not an aggregate and not a virtual (software) device.
struct OutputDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Has no inputs (no microphone).
    var isOutputOnly: Bool { Audio.streamChannels(id, scope: kAudioDevicePropertyScopeInput).isEmpty }

    /// What SoundMaxxing calls it: the name given in the panel, or macOS's.
    var displayName: String { Settings.speakerName(uid, or: name) }

    /// Whether a name typed on the command line means this speaker: its UID, or part of either name.
    func matches(_ query: String) -> Bool {
        uid == query || name.localizedCaseInsensitiveContains(query) || displayName.localizedCaseInsensitiveContains(query)
    }
}

/// Thin wrappers around the CoreAudio HAL property API.
enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, or fallback: T) -> T {
        var addr = address(selector, scope)
        var result = fallback
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        return status == noErr ? result : fallback
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0) }
        guard status == noErr, let value = result else { return nil }
        return value.takeRetainedValue() as String
    }

    static func ids(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var addr = address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &result) == noErr else { return [] }
        return result
    }

    static func device(uid: String) -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafeMutablePointer(to: &cfUID) {
            AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    static func uid(of device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    /// Latency of the device's first output stream, in frames.
    static func firstStreamLatency(_ device: AudioObjectID) -> UInt32 {
        guard let stream = ids(device, kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput).first else { return 0 }
        return value(stream, kAudioStreamPropertyLatency, or: UInt32(0))
    }
    /// What macOS says an output adds after its callback's timestamp (device plus stream latency), in ms.
    static func reportedLatencyMs(_ device: AudioObjectID) -> Double {
        let rate = max(sampleRate(of: device), 8000)
        let frames = Double(value(device, kAudioDevicePropertyLatency, scope: kAudioDevicePropertyScopeOutput, or: UInt32(0)))
            + Double(firstStreamLatency(device))
        return frames / rate * 1000
    }

    static func name(of device: AudioObjectID) -> String? { string(device, kAudioObjectPropertyName) }
    static func sampleRate(of device: AudioObjectID) -> Double {
        value(device, kAudioDevicePropertyNominalSampleRate, or: Float64(0))
    }

    /// Channel count of each stream in `scope`, in stream order.
    static func streamChannels(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [Int] {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    static func isAggregate(_ device: AudioObjectID) -> Bool {
        value(device, kAudioObjectPropertyClass, or: AudioClassID(0)) == kAudioAggregateDeviceClassID
    }

    /// Output devices a person would call a speaker.
    /// The real output devices. Read from macOS only when its device list has changed (or after 10 s, in
    /// case a change went unnoticed): it's asked often, and each read is many round trips to its sound
    /// service.
    static func outputDevices() -> [OutputDevice] {
        deviceCache.lock.lock()
        defer { deviceCache.lock.unlock() }
        if !deviceCache.watching {
            deviceCache.watching = true
            var addr = address(kAudioHardwarePropertyDevices)
            AudioObjectAddPropertyListenerBlock(system, &addr, deviceCache.queue) { _, _ in
                deviceCache.lock.lock()
                deviceCache.list = nil
                deviceCache.lock.unlock()
            }
        }
        let now = Date()
        if let list = deviceCache.list, now.timeIntervalSince(deviceCache.readAt) < 10 { return list }
        let list = readOutputDevices()
        deviceCache.list = list
        deviceCache.readAt = now
        return list
    }

    private final class DeviceCache {
        let lock = NSLock()
        let queue = DispatchQueue(label: "soundmaxxing.devices")
        var list: [OutputDevice]?
        var readAt = Date.distantPast
        var watching = false
    }
    private static let deviceCache = DeviceCache()

    private static func readOutputDevices() -> [OutputDevice] {
        ids(system, kAudioHardwarePropertyDevices).compactMap { id in
            guard !isAggregate(id),
                  !streamChannels(id, scope: kAudioDevicePropertyScopeOutput).isEmpty,
                  value(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioDevicePropertyScopeOutput, or: UInt32(1)) != 0
            else { return nil }
            let transport = value(id, kAudioDevicePropertyTransportType, or: UInt32(0))
            guard transport != kAudioDeviceTransportTypeVirtual,
                  let uid = uid(of: id), let name = name(of: id) else { return nil }
            return OutputDevice(id: id, uid: uid, name: name, transport: transport)
        }
    }

    /// The device's own volume (0...1), or nil if macOS can't change it (e.g. many HDMI displays).
    static func volume(of device: AudioObjectID) -> Float? {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &volume) == noErr else { return nil }
        return volume
    }

    /// The device's volume as a gain (0...1), following its own dB curve; 0 when muted.
    static func outputGain(of device: AudioObjectID) -> Float? {
        guard let scalar = volume(of: device) else { return nil }
        if value(device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, or: UInt32(0)) != 0 { return 0 }
        if scalar <= 0.0001 { return 0 }
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalarToDecibels,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(device, &addr) else { continue }
            var decibels = Float32(scalar)
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &decibels) == noErr, decibels.isFinite {
                return Float(pow(10, Double(decibels) / 20))
            }
        }
        return MultiSpeaker.gain(forLevel: Double(scalar))
    }

    /// The device's volume in dB on its own scale (−inf when muted), or nil when macOS can't say: no volume
    /// control, or a dB that doesn't follow the volume. AirPods report 0 dB at any volume (and a JBL did after
    /// reconnecting), which made the volume keys do nothing to the other speakers.
    static func currentDecibels(of device: AudioObjectID) -> Double? {
        guard let scalar = volume(of: device) else { return nil }
        if value(device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, or: UInt32(0)) != 0 { return -.infinity }
        for element in [kAudioObjectPropertyElementMain, 1] {
            var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibels,
                                                  mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(device, &addr) else { continue }
            var decibels = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &decibels) == noErr, decibels.isFinite else { continue }
            // Still at full volume below 90%: not a real reading.
            if scalar <= 0.9 && decibels > -0.5 { return nil }
            return Double(decibels)
        }
        return nil
    }

    /// A device's own volume scale in dB (macOS's model of it), for speakers whose volume SoundMaxxing sets.
    struct VolumeCurve {
        let device: AudioObjectID
        let element: AudioObjectPropertyElement
        let minDb: Double
        let maxDb: Double

        func db(forScalar scalar: Float) -> Double? {
            convert(kAudioDevicePropertyVolumeScalarToDecibels, Float32(max(0, min(1, scalar)))).map(Double.init)
        }

        func scalar(forDb db: Double) -> Float? {
            convert(kAudioDevicePropertyVolumeDecibelsToScalar, Float32(max(minDb, min(maxDb, db)))).map { max(0, min(1, Float($0))) }
        }

        private func convert(_ selector: AudioObjectPropertySelector, _ input: Float32) -> Float32? {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var value = input
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr, value.isFinite else { return nil }
            return value
        }
    }

    /// The device's volume scale, if macOS can set its volume and convert it to dB (a Bluetooth speaker,
    /// the Mac's own speakers); nil otherwise (most monitors and TVs).
    static func volumeCurve(of device: AudioObjectID) -> VolumeCurve? {
        guard volume(of: device) != nil else { return nil }
        for element in [kAudioObjectPropertyElementMain, 1] {
            var toDb = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalarToDecibels, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var toScalar = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeDecibelsToScalar, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            var rangeAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeRangeDecibels, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(device, &toDb), AudioObjectHasProperty(device, &toScalar), AudioObjectHasProperty(device, &rangeAddress) else { continue }
            var range = AudioValueRange()
            var size = UInt32(MemoryLayout<AudioValueRange>.size)
            guard AudioObjectGetPropertyData(device, &rangeAddress, 0, nil, &size, &range) == noErr,
                  range.mMaximum > range.mMinimum, range.mMinimum.isFinite else { continue }
            return VolumeCurve(device: device, element: element, minDb: range.mMinimum, maxDb: range.mMaximum)
        }
        return nil
    }

    /// Whether the device's output is muted (its own mute control).
    static func isMuted(_ device: AudioObjectID) -> Bool {
        value(device, kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, or: UInt32(0)) != 0
    }

    /// Mutes or unmutes the device's output, if it has a mute control.
    static func setMute(_ device: AudioObjectID, _ on: Bool) {
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return }
        var value = UInt32(on ? 1 : 0)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    /// Sets the device's own volume in dB, on its own scale, if it has a volume control.
    static func setDecibels(_ device: AudioObjectID, _ db: Double) {
        var addr = address(kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return }
        var value = Float32(db)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    static func setVolume(of device: AudioObjectID, to value: Float) {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        var volume = Float32(max(0, min(1, value)))
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
    }

    static var defaultOutput: AudioObjectID {
        value(system, kAudioHardwarePropertyDefaultOutputDevice, or: AudioObjectID(kAudioObjectUnknown))
    }

    @discardableResult
    static func setDefaultOutput(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = device
        return AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }

    /// Watches one device's volume and mute: `handler` runs on `queue` right after either changes (the
    /// volume keys, the panel's slider, or the device's own buttons). Keep the returned object alive.
    final class VolumeObservation {
        let device: AudioObjectID
        private let queue: DispatchQueue
        private var registered: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

        init(device: AudioObjectID, queue: DispatchQueue = .main, handler: @escaping () -> Void) {
            self.device = device
            self.queue = queue
            let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
                (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
                (kAudioDevicePropertyVolumeScalar, 1), (kAudioDevicePropertyVolumeScalar, 2),
                (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            ]
            for (selector, element) in selectors {
                var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
                guard AudioObjectHasProperty(device, &addr) else { continue }
                let block: AudioObjectPropertyListenerBlock = { _, _ in handler() }
                if AudioObjectAddPropertyListenerBlock(device, &addr, queue, block) == noErr { registered.append((addr, block)) }
            }
        }

        deinit {
            for (address, block) in registered {
                var addr = address
                AudioObjectRemovePropertyListenerBlock(device, &addr, queue, block)
            }
        }
    }

    /// Calls `handler` on the main queue whenever one of these system properties changes.
    static func observe(_ selectors: [AudioObjectPropertySelector], _ handler: @escaping () -> Void) {
        for selector in selectors {
            var addr = address(selector)
            AudioObjectAddPropertyListenerBlock(system, &addr, .main) { _, _ in handler() }
        }
    }
}
