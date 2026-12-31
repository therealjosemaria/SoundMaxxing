// Measures how SoundMaxxing's capture timestamps line up with an app's own timing on the lip-sync output.
// Plays a quiet chirp to "SoundMaxxing" from an IO proc (like any app), notes when that app was told the
// chirp is due at the output (its output timestamp), and asks SoundMaxxing when it captured it.
// offset = captured - due. Apps are then told latency = shared delay + offset.
// Needs SoundMaxxing started with SOUNDMAXXING_TEST_API=1, for /api/capturefind (see TestOptions.swift).
import CoreAudio
import Foundation

func device(_ uid: String) -> AudioObjectID? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf = uid as CFString; var id = AudioObjectID(0); var size = UInt32(4)
    let st = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, UInt32(MemoryLayout<CFString>.size), $0, &size, &id) }
    return st == noErr && id != 0 ? id : nil
}
func get<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ fallback: T) -> T {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var v = fallback; var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : fallback
}

let uid = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "SoundMaxxing_Device"
let rounds = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 5
let level: Float = CommandLine.arguments.count > 3 ? Float(CommandLine.arguments[3])! : 0.06
guard let dev = device(uid) else { print("no device \(uid)"); exit(1) }
let rate = get(dev, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0))
let latency = get(dev, kAudioDevicePropertyLatency, kAudioDevicePropertyScopeOutput, UInt32(0))
let safety = get(dev, kAudioDevicePropertySafetyOffset, kAudioDevicePropertyScopeOutput, UInt32(0))
var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
let ticksPerMs = 1e6 * Double(tb.denom) / Double(tb.numer)
print(String(format: "%@ at %.0f Hz: latency %u frames (%.1f ms), safety offset %u", uid, rate, latency, Double(latency) / rate * 1000, safety))

// The chirp SoundMaxxing looks for (TestSound.chirp): 30 ms, 800 Hz to 8 kHz, Hann window, peak 0.5.
let length = Int(0.030 * rate)
let chirp: [Float] = (0..<length).map { n in
    let t = Double(n) / rate, span = Double(length) / rate
    let phase = 2 * Double.pi * (800 * t + (8000 - 800) / (2 * span) * t * t)
    return Float(sin(phase) * 0.5 * (1 - cos(2 * Double.pi * Double(n) / Double(length - 1)))) * level * 2
}

final class Player {
    var pending = -1          // frames until the chirp starts (-1: none)
    var position = 0           // within the chirp, once started
    var dueHostTicks: Double = 0
    var lock = os_unfair_lock()
}
let player = Player()
var procID: AudioDeviceIOProcID?
let status = AudioDeviceCreateIOProcIDWithBlock(&procID, dev, nil) { _, _, _, output, outputTime in
    let buffers = UnsafeMutableAudioBufferListPointer(output)
    guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
    let channels = Int(first.mNumberChannels)
    let frames = Int(first.mDataByteSize) / (4 * channels)
    memset(data, 0, Int(first.mDataByteSize))
    os_unfair_lock_lock(&player.lock)
    defer { os_unfair_lock_unlock(&player.lock) }
    var frame = 0
    if player.pending >= 0 {
        if player.pending < frames {
            frame = player.pending
            let scalar = outputTime.pointee.mFlags.contains(.rateScalarValid) && outputTime.pointee.mRateScalar > 0 ? outputTime.pointee.mRateScalar : 1
            let ticksPerFrame = ticksPerMs * 1000 / (rate * scalar)
            player.dueHostTicks = Double(outputTime.pointee.mHostTime) + Double(frame) * ticksPerFrame
            player.pending = -1
            player.position = 0
        } else {
            player.pending -= frames
            return
        }
    }
    while player.position < chirp.count && frame < frames {
        for c in 0..<channels { data[frame * channels + c] = chirp[player.position] }
        player.position += 1
        frame += 1
    }
}
guard status == noErr, let procID else { print("io proc \(status)"); exit(1) }
AudioDeviceStart(dev, procID)
Thread.sleep(forTimeInterval: 0.5)

func find() -> (Double, Double)? {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:8770/api/capturefind?ms=1800")!, timeoutInterval: 5)
    request.setValue("1", forHTTPHeaderField: "X-SoundMaxxing")
    let done = DispatchSemaphore(value: 0)
    var result: (Double, Double)?
    URLSession.shared.dataTask(with: request) { data, _, _ in
        if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let at = json["atMs"] as? Double, let clarity = json["clarity"] as? Double { result = (at, clarity) }
        done.signal()
    }.resume()
    done.wait()
    return result
}

var offsets: [Double] = []
for round in 1...rounds {
    os_unfair_lock_lock(&player.lock)
    player.pending = Int(0.2 * rate) + Int.random(in: 0..<512)
    player.position = chirp.count
    os_unfair_lock_unlock(&player.lock)
    Thread.sleep(forTimeInterval: 1.0)
    os_unfair_lock_lock(&player.lock)
    let due = player.dueHostTicks / ticksPerMs
    os_unfair_lock_unlock(&player.lock)
    guard let (captured, clarity) = find() else { print("round \(round): not found"); continue }
    let offset = captured - due
    print(String(format: "round %d: captured %.2f ms after it was due at the output (clarity %.0f)", round, offset, clarity))
    if clarity >= 8 { offsets.append(offset) }
    Thread.sleep(forTimeInterval: 0.6)
}
AudioDeviceStop(dev, procID)
AudioDeviceDestroyIOProcID(dev, procID)
offsets.sort()
if !offsets.isEmpty { print(String(format: "median offset %.2f ms (range %.2f to %.2f) over %d", offsets[offsets.count / 2], offsets.first!, offsets.last!, offsets.count)) }
