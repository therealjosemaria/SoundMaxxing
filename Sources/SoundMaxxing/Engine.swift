import AudioToolbox
import CoreAudio
import Darwin
import Foundation

// SoundMaxxing's playback engine.
//
// It captures everything the Mac plays (a process tap that mutes the apps' own output while it's read)
// and plays the sound itself on every ticked speaker. All speakers share one timeline, the Mac's host
// clock: a sound captured at time C is heard everywhere at C + `delay`. Each speaker's callback knows
// when the samples it writes will be heard (its timestamp plus its latency), so it reads the capture at
// exactly the matching moment. Speakers can't drift apart. A speaker's latency is what macOS reports
// plus what the speaker states or what's typical for it (see `Timing`). The microphone is used only
// while a sync or a balance runs, and only when the person allows it (see `Listening.swift`).

enum HostTicks {
    static let perMs: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1_000_000 * Double(info.denom) / Double(info.numer)
    }()
    static var perSecond: Double { perMs * 1000 }
    static var now: Double { Double(mach_absolute_time()) }
}

// MARK: - Captured sound

/// Stereo sound captured from the Mac, tied to the host clock. One writer (the capture), many readers.
final class CaptureRing {
    struct Position {
        let written: Int
        let anchorTicks: Double
        let anchorIndex: Int
        let ticksPerFrame: Double

        func index(atTicks ticks: Double) -> Double { Double(anchorIndex) + (ticks - anchorTicks) / ticksPerFrame }
    }

    let capacity: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var written = 0
    private var anchorTicks = 0.0
    private var anchorIndex = 0
    private var ticksPerFrame = 0.0

    init(seconds: Double, maxRate: Double) {
        capacity = Int(seconds * maxRate)
        left = .allocate(capacity: capacity)
        right = .allocate(capacity: capacity)
        left.initialize(repeating: 0, count: capacity)
        right.initialize(repeating: 0, count: capacity)
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        left.deallocate()
        right.deallocate()
        lock.deallocate()
    }

    func reset() {
        os_unfair_lock_lock(lock)
        written = 0
        ticksPerFrame = 0
        os_unfair_lock_unlock(lock)
    }

    /// Capture thread: adds interleaved frames whose first one was captured at `hostTicks`.
    func append(_ data: UnsafePointer<Float>, channels: Int, frames: Int, hostTicks: Double, ticksPerFrame tpf: Double) {
        os_unfair_lock_lock(lock)
        let start = written
        os_unfair_lock_unlock(lock)
        for frame in 0..<frames {
            let slot = (start + frame) % capacity
            let l = data[frame * channels], r = channels > 1 ? data[frame * channels + 1] : l
            left[slot] = l.isFinite ? l : 0
            right[slot] = r.isFinite ? r : 0
        }
        os_unfair_lock_lock(lock)
        written = start + frames
        anchorTicks = hostTicks
        anchorIndex = start
        ticksPerFrame = tpf
        os_unfair_lock_unlock(lock)
    }

    func position() -> Position? {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        guard ticksPerFrame > 0 else { return nil }
        return Position(written: written, anchorTicks: anchorTicks, anchorIndex: anchorIndex, ticksPerFrame: ticksPerFrame)
    }

    /// Whether the frames the interpolator needs around fractional index `x` are stored and not about to
    /// be overwritten.
    @inline(__always) func readable(_ x: Double, _ position: Position) -> Bool {
        x - Double(SincTable.halfTaps) >= Double(max(0, position.written - capacity + 64))
            && x + Double(SincTable.halfTaps + 1) < Double(position.written)
    }

    /// One stored frame, exactly (no interpolation).
    @inline(__always) func frame(_ index: Int, l: inout Float, r: inout Float) {
        let slot = index % capacity
        l = left[slot]
        r = right[slot]
    }

    /// Windowed-sinc interpolation at fractional index `x`, both channels with the same coefficients.
    @inline(__always) func interpolate(_ x: Double, _ coefficients: UnsafeMutablePointer<Float>, l: inout Float, r: inout Float) {
        let base = Int(x.rounded(.down))
        let phase = (x - Double(base)) * Double(SincTable.phases)
        let row = min(Int(phase), SincTable.phases - 1)
        let blend = Float(phase - Double(row))
        let c0 = coefficients + row * SincTable.taps, c1 = c0 + SincTable.taps
        let first = base - SincTable.halfTaps + 1
        var sumL: Float = 0, sumR: Float = 0
        let start = first % capacity
        if start + SincTable.taps <= capacity {
            let pl = left + start, pr = right + start
            for t in 0..<SincTable.taps {
                let c = c0[t] + blend * (c1[t] - c0[t])
                sumL += pl[t] * c
                sumR += pr[t] * c
            }
        } else {
            for t in 0..<SincTable.taps {
                let c = c0[t] + blend * (c1[t] - c0[t])
                let slot = (first + t) % capacity
                sumL += left[slot] * c
                sumR += right[slot] * c
            }
        }
        l = sumL
        r = sumR
    }
}

/// Coefficients for windowed-sinc interpolation: a 64-tap Kaiser-windowed sinc, tabulated at 512
/// fractional positions (blended linearly in between). Flat to about 20 kHz and no audible aliasing:
/// measured unwanted tones stay below -96 dB, where 4-point cubic interpolation made some at -8 dB.
/// `cutoff` is relative to the input's Nyquist frequency; below 1 when converting down to a lower rate.
final class SincTable {
    static let halfTaps = 32
    static let taps = 64
    static let phases = 512
    let cutoff: Double
    let coefficients: UnsafeMutablePointer<Float>

    init(cutoff: Double) {
        self.cutoff = cutoff
        coefficients = .allocate(capacity: (Self.phases + 1) * Self.taps)
        let beta = 9.0
        func besselI0(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1..<40 { term *= (x / 2) / Double(k); sum += term * term }
            return sum
        }
        let i0Beta = besselI0(beta)
        for row in 0...Self.phases {
            let fraction = Double(row) / Double(Self.phases)
            var values = [Double](repeating: 0, count: Self.taps)
            for t in 0..<Self.taps {
                // Tap t reads input frame (base - halfTaps + 1 + t); its distance from the point x = base + fraction.
                let distance = fraction + Double(Self.halfTaps - 1 - t)
                let window = besselI0(beta * max(0, 1 - pow(distance / Double(Self.halfTaps), 2)).squareRoot()) / i0Beta
                let sinc = distance == 0 ? cutoff : sin(Double.pi * cutoff * distance) / (Double.pi * distance)
                values[t] = sinc * window
            }
            let sum = values.reduce(0, +)  // exactly unity gain at every position
            for t in 0..<Self.taps { coefficients[row * Self.taps + t] = Float(values[t] / sum) }
        }
    }

    deinit { coefficients.deallocate() }

    /// Converting from `inputRate` to `outputRate`: keep 20 kHz, and stay below the lower Nyquist frequency.
    static func cutoff(inputRate: Double, outputRate: Double) -> Double {
        0.952 * min(1, outputRate / max(inputRate, 1))
    }

    private static var cache: [Int: SincTable] = [:]
    private static let cacheLock = NSLock()

    /// A shared table for this conversion. Tables are kept for the app's lifetime, so a pointer to their
    /// coefficients stays valid on the audio thread.
    static func shared(inputRate: Double, outputRate: Double) -> SincTable {
        let cutoff = cutoff(inputRate: inputRate, outputRate: outputRate)
        let key = Int((cutoff * 1000).rounded())
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let table = cache[key] { return table }
        let table = SincTable(cutoff: Double(key) / 1000)
        cache[key] = table
        return table
    }
}

/// Recent mono samples tied to the host clock: the microphone, while a sync or balance listens. Its
/// memory (3 MB) is there only while it listens.
final class TimedRing {
    private let lock = NSLock()
    private var buffer: [Float] = []
    private let capacity: Int
    private var written = 0
    private var rate: Double = 0
    private var anchorMs: Double = 0
    private var anchorIndex = 0

    init(seconds: Double, maxRate: Double) {
        capacity = Int(seconds * maxRate)
    }

    /// Empties it; `listening` makes room for recording, otherwise its memory goes.
    func reset(listening: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        written = 0
        rate = 0
        if listening, buffer.count != capacity { buffer = [Float](repeating: 0, count: capacity) }
        if !listening { buffer = [] }
    }

    func append(_ samples: UnsafeBufferPointer<Float>, startMs: Double, rate newRate: Double) {
        lock.lock(); defer { lock.unlock() }
        guard !buffer.isEmpty else { return }
        if rate > 0 {
            let expected = anchorMs + Double(written - anchorIndex) / rate * 1000
            if newRate != rate || abs(expected - startMs) > 5 { written = 0 }
        }
        rate = newRate
        anchorMs = startMs
        anchorIndex = written
        let capacity = buffer.count
        for sample in samples {
            buffer[written % capacity] = sample
            written += 1
        }
    }

    var currentRate: Double? {
        lock.lock(); defer { lock.unlock() }
        return rate > 0 ? rate : nil
    }

    /// `count` samples from host time `fromMs`, or nil if they aren't all recorded yet.
    func read(fromMs: Double, count: Int) -> [Float]? {
        lock.lock(); defer { lock.unlock() }
        guard rate > 0 else { return nil }
        let first = Int((Double(anchorIndex) + (fromMs - anchorMs) / 1000 * rate).rounded())
        guard first >= max(0, written - buffer.count), first + count <= written else { return nil }
        return (first..<(first + count)).map { buffer[$0 % buffer.count] }
    }
}

// MARK: - Capture

/// Captures everything the Mac plays, except SoundMaxxing itself, through a process tap. While it runs,
/// the apps' own output is muted and the engine plays the sound instead.
final class Capture {
    let ring: CaptureRing
    /// The microphone, while a sync or balance listens (recorded in the same callback as the capture).
    let microphone = TimedRing(seconds: 8, maxRate: 96_000)
    private(set) var isRunning = false
    private(set) var includesMicrophone = false
    private(set) var rate: Double = 48_000

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tapIndex = 0
    private var lastCallbackTicks = 0.0
    private var startTicks = 0.0
    private var mono = [Float](repeating: 0, count: 16_384)

    init(ring: CaptureRing) { self.ring = ring }

    var isStalled: Bool { isRunning && HostTicks.now - max(lastCallbackTicks, startTicks) > 2500 * HostTicks.perMs }

    /// The capture has delivered sound since it last started (so the apps are muted by it again).
    var isFlowing: Bool { isRunning && lastCallbackTicks > startTicks }

    /// macOS changed the capture's sample rate (Music does for some lossless songs): its timestamps
    /// would be read wrongly, so it must start again.
    var rateChanged: Bool { isRunning && Audio.sampleRate(of: aggregate) != rate }

    /// The last `ms` of captured sound (mono) and when its first frame was captured (host ms). For tests.
    func recent(ms: Double) -> (samples: [Float], startMs: Double)? {
        guard ms.isFinite, ms > 0, let position = ring.position() else { return nil }
        let count = min(Int(min(ms, 4000) / 1000 * rate), ring.capacity - 4096, position.written)
        guard count > 0 else { return nil }
        let first = position.written - count
        var samples = [Float](repeating: 0, count: count)
        var l: Float = 0, r: Float = 0
        for i in 0..<count {
            ring.frame(first + i, l: &l, r: &r)
            samples[i] = (l + r) * 0.5
        }
        let startTicks = position.anchorTicks + Double(first - position.anchorIndex) * position.ticksPerFrame
        return (samples, startTicks / HostTicks.perMs)
    }

    /// `clockUID`: an output without inputs that paces the capture. Its clock only paces it (timestamps
    /// come from the host clock). A device with inputs would start its microphone, so normally none is used.
    /// With `withMicrophone` (only while a sync or balance listens, with permission), the clock is the
    /// microphone and it's recorded in the same callback. Never start the microphone separately while a
    /// capture runs: on macOS 26.6 that froze the audio service.
    func start(clockUID: String, withMicrophone: Bool = false) throws {
        stop()
        guard #available(macOS 14.2, *) else { throw EngineError.unsupported }
        guard let clock = Audio.device(uid: clockUID) else { throw EngineError.noClock }
        let clockInputs = Audio.streamChannels(clock, scope: kAudioDevicePropertyScopeInput).count
        guard withMicrophone ? clockInputs > 0 : clockInputs == 0 else { throw EngineError.noClock }
        let tapUUID = try makeTap()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SoundMaxxing Capture",
            kAudioAggregateDeviceUIDKey: "soundmaxxing.capture." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceIsStackedKey: 0,
            kAudioAggregateDeviceMainSubDeviceKey: clockUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clockUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUUID, kAudioSubTapDriftCompensationKey: 1]],
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        var status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate)
        guard status == noErr else {
            stop()
            throw EngineError.device(status)
        }
        rate = Audio.sampleRate(of: aggregate)
        tapIndex = clockInputs  // the clock's own inputs (the microphone, if any) come first
        includesMicrophone = withMicrophone
        ring.reset()
        microphone.reset(listening: withMicrophone)
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate, nil) { [weak self] _, input, inputTime, output, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(output) {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            self?.consume(input, inputTime.pointee)
        }
        guard status == noErr, let procID else {
            stop()
            throw EngineError.device(status)
        }
        startTicks = HostTicks.now
        lastCallbackTicks = 0
        status = AudioDeviceStart(aggregate, procID)
        guard status == noErr else {
            stop()
            throw EngineError.device(status)
        }
        isRunning = true
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
        }
        procID = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown, #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tap) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
        includesMicrophone = false
        isRunning = false
    }

    @available(macOS 14.2, *)
    private func makeTap() throws -> String {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: Self.excludedProcesses())
        description.uuid = UUID()
        description.name = "SoundMaxxing"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped  // if SoundMaxxing stops reading, the apps play normally again
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else {
            tap = AudioObjectID(kAudioObjectUnknown)
            throw EngineError.capture
        }
        return description.uuid.uuidString
    }

    /// SoundMaxxing itself (it plays the speakers; capturing that would feed back), plus an app named
    /// in SOUNDMAXXING_TAP_EXCLUDE (a test browser on this Mac).
    private static func excludedProcesses() -> [AudioObjectID] {
        var excluded: [AudioObjectID] = []
        var pid = getpid()
        var me = AudioObjectID(kAudioObjectUnknown)
        var addr = Audio.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(Audio.system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &me) == noErr,
           me != kAudioObjectUnknown {
            excluded.append(me)
        }
        if let prefix = ProcessInfo.processInfo.environment["SOUNDMAXXING_TAP_EXCLUDE"], !prefix.isEmpty {
            excluded += Audio.ids(Audio.system, kAudioHardwarePropertyProcessObjectList).filter {
                (Audio.string($0, kAudioProcessPropertyBundleID) ?? "").hasPrefix(prefix)
            }
        }
        return excluded
    }

    private func consume(_ input: UnsafePointer<AudioBufferList>, _ time: AudioTimeStamp) {
        lastCallbackTicks = HostTicks.now
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard time.mFlags.contains(.hostTimeValid) else { return }
        let scalar = time.mFlags.contains(.rateScalarValid) && time.mRateScalar > 0 ? time.mRateScalar : 1
        let ticksPerFrame = HostTicks.perSecond / (rate * scalar)
        let hostTicks = Double(time.mHostTime)
        if includesMicrophone, buffers.count > 0, let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
            let channels = max(Int(buffers[0].mNumberChannels), 1)
            let frames = min(Int(buffers[0].mDataByteSize) / (MemoryLayout<Float>.size * channels), mono.count)
            mono.withUnsafeMutableBufferPointer { out in
                for frame in 0..<frames { out[frame] = data[frame * channels] }
                microphone.append(UnsafeBufferPointer(rebasing: out[0..<frames]), startMs: hostTicks / HostTicks.perMs, rate: rate)
            }
        }
        guard tapIndex < buffers.count, let data = buffers[tapIndex].mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = max(Int(buffers[tapIndex].mNumberChannels), 1)
        let frames = Int(buffers[tapIndex].mDataByteSize) / (MemoryLayout<Float>.size * channels)
        ring.append(data, channels: channels, frames: frames, hostTicks: hostTicks, ticksPerFrame: ticksPerFrame)
    }
}

// MARK: - One speaker

/// One speaker played by the engine.
final class DeviceOutput {
    let uid: String
    let device: AudioObjectID
    let rate: Double
    /// From the callback's timestamp to the sound: what macOS reports plus the speaker's hidden delay.
    var latencyTicks: Double
    /// Software volume (0...1).
    var gain: Float = 1
    /// TVs and monitors mute their speakers after a moment of digital silence and take a while to wake
    /// up, which cuts off the start of the next song. Inaudible noise (about -76 dB) keeps them awake.
    let keepAwake: Bool
    private var noiseState: UInt32 = 0x9E3779B9
    private(set) var underruns = 0
    private(set) var callbacks = 0
    private var procID: AudioDeviceIOProcID?
    private unowned let engine: PlaybackEngine
    /// Same clock as the capture: frames are copied exactly, with no conversion at all.
    private let sharesCaptureClock: Bool
    private var nextExactFrame: Int?
    /// Coefficients for converting from the capture's rate (a pointer, so the audio thread can read it
    /// while MultiSpeaker's queue swaps it).
    private var coefficients: UnsafeMutablePointer<Float>
    private var preparedCaptureRate = 0.0
    /// Planned test sounds: when each should start being heard, the samples, and a gain.
    private var planned: [(ticks: Double, sound: TestSound, gain: Float)] = []
    private let plannedLock = NSLock()

    init?(uid: String, hiddenMs: Double, engine: PlaybackEngine) {
        guard let device = Audio.device(uid: uid) else { return nil }
        self.uid = uid
        self.device = device
        self.engine = engine
        rate = max(Audio.sampleRate(of: device), 8000)
        latencyTicks = (Audio.reportedLatencyMs(device) + hiddenMs) * HostTicks.perMs
        let transport = Audio.value(device, kAudioDevicePropertyTransportType, or: UInt32(0))
        keepAwake = transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort
        let domain = Audio.value(device, kAudioDevicePropertyClockDomain, or: UInt32(0))
        sharesCaptureClock = domain != 0 && domain == engine.captureClockDomain
        coefficients = SincTable.shared(inputRate: engine.capture.rate, outputRate: rate).coefficients
        preparedCaptureRate = engine.capture.rate
    }

    /// Follows the capture's sample rate (it can change when the capture restarts).
    func prepare(captureRate: Double) {
        guard captureRate != preparedCaptureRate else { return }
        coefficients = SincTable.shared(inputRate: captureRate, outputRate: rate).coefficients
        preparedCaptureRate = captureRate
    }

    deinit { stop() }

    /// Plans a test sound to start being heard at host time `atMs`. Plan it well ahead: a speaker renders
    /// its sound up to its whole latency (hundreds of ms for Bluetooth) in advance.
    func schedule(_ sound: TestSound, atMs: Double, gain: Float) {
        plannedLock.lock()
        planned.append((atMs * HostTicks.perMs, sound, gain))
        plannedLock.unlock()
    }

    /// macOS changed this speaker's sample rate since it started: it must start again to stay in time.
    var rateChanged: Bool { max(Audio.sampleRate(of: device), 8000) != rate }

    /// Follows what macOS reports now (it can change, e.g. when a Bluetooth speaker reconnects).
    func setHidden(_ hiddenMs: Double) {
        latencyTicks = (Audio.reportedLatencyMs(device) + hiddenMs) * HostTicks.perMs
    }

    func start() -> Bool {
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { [unowned self] _, _, _, output, outputTime in
            self.render(output, outputTime.pointee)
        }
        guard status == noErr, let proc else { return false }
        guard AudioDeviceStart(device, proc) == noErr else {
            AudioDeviceDestroyIOProcID(device, proc)
            return false
        }
        procID = proc
        return true
    }

    func stop() {
        if let procID {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        }
        procID = nil
    }

    private func render(_ output: UnsafeMutablePointer<AudioBufferList>, _ time: AudioTimeStamp) {
        callbacks += 1
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        guard time.mFlags.contains(.hostTimeValid) else { return }
        let scalar = time.mFlags.contains(.rateScalarValid) && time.mRateScalar > 0 ? time.mRateScalar : 1
        let ticksPerFrame = HostTicks.perSecond / (rate * scalar)
        let firstHeard = Double(time.mHostTime) + latencyTicks

        let ring = engine.ring
        let frameCount = buffers.first.map { Int($0.mDataByteSize) / (MemoryLayout<Float>.size * max(Int($0.mNumberChannels), 1)) } ?? 0
        var readable = false
        var x0 = 0.0, step = 0.0
        var exactStart: Int?
        if let position = ring.position() {
            x0 = position.index(atTicks: firstHeard - engine.delayTicks)
            step = ticksPerFrame / position.ticksPerFrame
            readable = ring.readable(x0, position) && ring.readable(x0 + Double(max(frameCount - 1, 0)) * step, position)
            if readable && sharesCaptureClock && abs(step - 1) < 2e-6 {
                // Exact copies, contiguous from one callback to the next; a jump in timing starts afresh.
                if let next = nextExactFrame, abs(x0 - Double(next)) < 0.75 { exactStart = next } else { exactStart = Int(x0.rounded()) }
                nextExactFrame = exactStart! + frameCount
            } else {
                nextExactFrame = nil
            }
            if !readable && Double(time.mHostTime) > engine.graceUntilTicks { underruns += 1 }
        }
        let gain = self.gain
        let coefficients = self.coefficients
        let split = buffers.count >= 2  // one buffer per channel: the first gets left, the second right
        let music = readable && !engine.musicMuted
        let bufferEnd = firstHeard + Double(frameCount) * ticksPerFrame
        var active: [(ticks: Double, sound: TestSound, gain: Float)] = []
        if plannedLock.try() {
            planned.removeAll { $0.ticks + Double($0.sound.count + 64) * ticksPerFrame < firstHeard }
            active = planned.filter { $0.ticks < bufferEnd }
            plannedLock.unlock()
        }
        for frame in 0..<frameCount {
            var l: Float = 0, r: Float = 0
            if music {
                if let start = exactStart {
                    ring.frame(start + frame, l: &l, r: &r)
                } else {
                    ring.interpolate(x0 + Double(frame) * step, coefficients, l: &l, r: &r)
                }
                l *= gain
                r *= gain
            }
            for item in active {
                let k = Int(((firstHeard + Double(frame) * ticksPerFrame - item.ticks) / ticksPerFrame).rounded())
                if k >= 0 && k < item.sound.count {
                    let value = item.sound.samples[k] * item.gain
                    l += value
                    r += value
                }
            }
            if keepAwake {
                noiseState = noiseState &* 1_664_525 &+ 1_013_904_223
                let noise = (Float(noiseState >> 8) / Float(1 << 24) - 0.5) * 0.0003
                l += noise
                r -= noise
            }
            for index in 0..<buffers.count {
                guard let data = buffers[index].mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = max(Int(buffers[index].mNumberChannels), 1)
                if split {
                    if index < 2 { data[frame * channels] = index == 0 ? l : r }
                } else if channels == 1 {
                    data[frame] = (l + r) / 2
                } else {
                    data[frame * channels] = l
                    data[frame * channels + 1] = r
                }
            }
        }
    }
}

// MARK: - The engine

final class PlaybackEngine {
    let ring = CaptureRing(seconds: 4, maxRate: 96_000)
    private(set) lazy var capture = Capture(ring: ring)
    private(set) var outputs: [String: DeviceOutput] = [:]
    /// The shared timeline: a sound captured at C is heard at C + delay on every speaker.
    private(set) var delayTicks: Double = 300 * HostTicks.perMs
    var delayMs: Double { delayTicks / HostTicks.perMs }
    var isRunning: Bool { capture.isRunning }
    /// Right after the capture (re)starts, speakers have nothing to play for one delay; that's not a problem.
    private(set) var graceUntilTicks = 0.0
    /// The clock domain of the device pacing the capture: speakers in it get exact copies.
    private(set) var captureClockDomain: UInt32 = 0
    /// While a sync or balance listens: speakers play only their test sounds.
    var musicMuted = false
    /// The device whose clock paces the capture now.
    private(set) var clockUID: String?
    private var lastUnderruns: [String: Int] = [:]
    /// The shared delay at most, whatever a device reports: room for AirPlay speakers (about 2 seconds),
    /// and well inside what the capture keeps (4 seconds).
    static let maxDelayMs = 3000.0
    /// Extra time after speakers ran short of captured sound (see `checkUnderruns`), on top of what the
    /// devices need. 20 ms more each time, up to `maxExtraMs`; 20 ms less after each 5 minutes without a
    /// shortfall; none after Sync.
    private(set) var extraMs = 0.0
    static let maxExtraMs = 60.0
    private var extraChangedTicks = 0.0
    /// Each move of the shared delay is a small jump on every device, so it moves seldom: up at once (with
    /// 20 ms to spare, so a device that needs a little more each time doesn't move it every check), down
    /// only once everyone has needed less for 30 seconds.
    static let headroomMs = 20.0
    static let lowerAfterSeconds = 30.0
    private var lowerSinceTicks: Double?
    private var highestWantedWhileLower = 0.0

    /// Starts capturing (muting the apps) and playing on `speakers`.
    func start(speakers: [String], hiddenMs: [String: Double], clockUID: String) throws {
        try capture.start(clockUID: clockUID)
        self.clockUID = clockUID
        captureClockDomain = Audio.device(uid: clockUID).map { Audio.value($0, kAudioDevicePropertyClockDomain, or: UInt32(0)) } ?? 0
        graceUntilTicks = HostTicks.now + delayTicks + 800 * HostTicks.perMs
        setSpeakers(speakers, hiddenMs: hiddenMs)
    }

    func stop() {
        for output in outputs.values { output.stop() }
        outputs = [:]
        capture.stop()
        extraMs = 0
    }

    /// Restarts just the capture: to add the microphone while a sync or balance listens, and to take it
    /// away again right after.
    func restartCapture(clockUID: String, withMicrophone: Bool) throws {
        try capture.start(clockUID: clockUID, withMicrophone: withMicrophone)
        self.clockUID = clockUID
        graceUntilTicks = HostTicks.now + delayTicks + 800 * HostTicks.perMs
    }

    /// Makes the playing speakers exactly these, each `hiddenMs` later than macOS reports. Starts again
    /// any speaker that reconnected or whose sample rate changed, and follows any change in what macOS
    /// reports. Called every couple of seconds, so timing stays right on its own. Returns the speakers it
    /// (re)started.
    @discardableResult
    func setSpeakers(_ speakers: [String], hiddenMs: [String: Double]) -> [String] {
        let wanted = Set(speakers)
        for (uid, output) in outputs where !wanted.contains(uid) || Audio.device(uid: uid) != output.device || output.rateChanged {
            output.stop()
            outputs[uid] = nil
            lastUnderruns[uid] = nil
        }
        var started: [String] = []
        for uid in speakers where outputs[uid] == nil {
            guard let output = DeviceOutput(uid: uid, hiddenMs: hiddenMs[uid] ?? 0, engine: self), output.start() else { continue }
            outputs[uid] = output
            started.append(uid)
        }
        for (uid, output) in outputs {
            output.setHidden(hiddenMs[uid] ?? 0)
            output.prepare(captureRate: capture.rate)
        }
        return started
    }

    /// Sync All Speakers: starts every speaker's stream afresh, clearing whatever a speaker built up
    /// (such as a Bluetooth speaker's buffer after a dropout). The capture keeps running.
    func restartSpeakers(_ speakers: [String], hiddenMs: [String: Double]) {
        restart(Set(outputs.keys), speakers: speakers, hiddenMs: hiddenMs)
    }

    /// Starts these speakers' streams afresh (see `restartSpeakers`); the others play on.
    func restart(_ uids: Set<String>, speakers: [String], hiddenMs: [String: Double]) {
        for uid in uids {
            outputs[uid]?.stop()
            outputs[uid] = nil
            lastUnderruns[uid] = nil
        }
        setSpeakers(speakers, hiddenMs: hiddenMs)
    }

    /// Picks the shared delay: enough for the slowest speaker (and iPhones or iPads) plus a margin, so
    /// every speaker can find its samples already captured, plus any extra time added after speakers ran
    /// short. `fromScratch` (Sync) drops that extra time. Never more than `maxDelayMs`.
    func updateDelay(pagesNeedMs: Double, fromScratch: Bool = false) {
        if fromScratch { extraMs = 0 }
        let slowest = outputs.values.map { $0.latencyTicks / HostTicks.perMs }.filter(\.isFinite).max() ?? 0
        let pages = pagesNeedMs.isFinite ? pagesNeedMs : 0
        let wanted = min(max(slowest + 90, pages, 120) + extraMs, Self.maxDelayMs)
        func set(_ ms: Double) { delayTicks = (min(ms, Self.maxDelayMs) / 10).rounded(.up) * 10 * HostTicks.perMs }
        if fromScratch {
            set(wanted)
            lowerSinceTicks = nil
        } else if wanted > delayMs {
            set(wanted + Self.headroomMs)
            lowerSinceTicks = nil
        } else if delayMs - wanted > Self.headroomMs + 15 {
            // Everyone needs less: lower it once that has lasted, to the most anyone needed meanwhile.
            let now = HostTicks.now
            if lowerSinceTicks == nil { highestWantedWhileLower = wanted }
            let since = lowerSinceTicks ?? now
            lowerSinceTicks = since
            highestWantedWhileLower = max(highestWantedWhileLower, wanted)
            if now - since > Self.lowerAfterSeconds * 1000 * HostTicks.perMs {
                set(highestWantedWhileLower + Self.headroomMs)
                lowerSinceTicks = nil
            }
        } else {
            lowerSinceTicks = nil
        }
    }

    /// Called every couple of seconds: if a speaker ran out of captured sound, give everyone 20 ms more
    /// (see `extraMs`); after 5 minutes without that, 20 ms less. Call `updateDelay` after it.
    func checkUnderruns() -> Bool {
        var starved = false
        for (uid, output) in outputs {
            if output.underruns - (lastUnderruns[uid] ?? 0) > 3 { starved = true }
            lastUnderruns[uid] = output.underruns
        }
        let now = HostTicks.now
        if starved {
            extraMs = min(extraMs + 20, Self.maxExtraMs)
            extraChangedTicks = now
        } else if extraMs > 0, now - extraChangedTicks > 300_000 * HostTicks.perMs {
            extraMs = max(0, extraMs - 20)
            extraChangedTicks = now
        }
        return starved
    }
}

enum EngineError: LocalizedError {
    case unsupported
    case capture
    case noClock
    case device(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "Multi-Speaker needs macOS 14.2 or later."
        case .capture:
            return "SoundMaxxing needs permission to capture your Mac's sound. Turn it on in "
                + "System Settings > Privacy & Security > Screen & System Audio Recording."
        case .noClock:
            return "SoundMaxxing needs a speaker without a microphone, like the Mac's own speakers, to keep time."
        case .device(let status):
            return "macOS couldn't start capturing sound (error \(status))."
        }
    }
}
