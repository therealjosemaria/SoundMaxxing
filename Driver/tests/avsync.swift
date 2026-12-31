// End-to-end lip-sync check with the same machinery Safari's video player uses on macOS
// (AVSampleBufferAudioRenderer + AVSampleBufferRenderSynchronizer, whose clock the picture follows).
// Plays silence with a quiet chirp at media time 1.0 s on the Mac's output. The synchronizer says when
// media time 1.0 is presented (when the picture for 1.0 s would show); SoundMaxxing says when it captured
// the chirp, and it's heard one shared delay after that. Error = heard - shown (+ = sound late).
// Needs SoundMaxxing started with SOUNDMAXXING_TEST_API=1, for /api/capturefind (see TestOptions.swift).
import AVFoundation
import CoreMedia
import Foundation

let rate = 48000.0
let level: Float = CommandLine.arguments.count > 1 ? Float(CommandLine.arguments[1])! : 0.03
var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
let ticksPerMs = 1e6 * Double(tb.denom) / Double(tb.numer)

func api(_ path: String) -> [String: Any]? {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:8770\(path)")!, timeoutInterval: 5)
    request.setValue("1", forHTTPHeaderField: "X-SoundMaxxing")
    let done = DispatchSemaphore(value: 0)
    var result: [String: Any]?
    URLSession.shared.dataTask(with: request) { data, _, _ in
        if let data { result = try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
        done.signal()
    }.resume()
    done.wait()
    return result
}

// 2 s of stereo float: silence, the chirp at 1.0 s.
let frames = Int(2 * rate)
var samples = [Float](repeating: 0, count: frames * 2)
let length = Int(0.030 * rate)
for n in 0..<length {
    let t = Double(n) / rate, span = Double(length) / rate
    let phase = 2 * Double.pi * (800 * t + (8000 - 800) / (2 * span) * t * t)
    let v = Float(sin(phase) * 0.5 * (1 - cos(2 * Double.pi * Double(n) / Double(length - 1)))) * level * 2
    samples[(Int(rate) + n) * 2] = v
    samples[(Int(rate) + n) * 2 + 1] = v
}
var asbd = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                       mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                       mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
                                       mBitsPerChannel: 32, mReserved: 0)
var format: CMAudioFormatDescription?
CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
var block: CMBlockBuffer?
let bytes = samples.count * 4
CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
var buffer: CMSampleBuffer?
var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
var sampleSize = 8
CMSampleBufferCreate(allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                     sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
                     sampleBufferOut: &buffer)

guard let status = api("/api/status"), let delayMs = status["delayMs"] as? Double else { print("SoundMaxxing isn't answering"); exit(1) }
print(String(format: "Mac output: %@, shared delay %.0f ms", status["masterDevice"] as? String ?? "?", delayMs))

let renderer = AVSampleBufferAudioRenderer()
let synchronizer = AVSampleBufferRenderSynchronizer()
synchronizer.addRenderer(renderer)
renderer.enqueue(buffer!)
synchronizer.setRate(1, time: .zero)
Thread.sleep(forTimeInterval: 0.6)
// When media time 1.0 s is presented, in host time.
let shownHost = CMSyncConvertTime(CMTime(value: 48000, timescale: 48000), from: synchronizer.timebase, to: CMClockGetHostTimeClock())
let shownMs = Double(CMClockConvertHostTimeToSystemUnits(shownHost)) / ticksPerMs
Thread.sleep(forTimeInterval: 1.4)
synchronizer.setRate(0, time: .zero)
guard let found = api("/api/capturefind?ms=1800"), let captured = found["atMs"] as? Double else { print("chirp not found"); exit(1) }
let heard = captured + delayMs
print(String(format: "sound heard %.1f ms after its picture would show (+ = sound late)", heard - shownMs))
