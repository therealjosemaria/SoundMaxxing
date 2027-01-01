import Foundation

// Sound for iPhones and iPads.
//
// Each sample rate the pages play at (usually 48 kHz) gets its own feed: the Mac converts the captured
// sound to that rate itself, with the same windowed-sinc interpolator as the speakers, so the browser
// never has to convert it (Safari does that with plain linear interpolation). Chunks of 1024 frames are
// stamped with the Mac time of their first frame and compressed without loss.

/// One feed: the capture converted to `rate`, in timestamped chunks.
final class PageFeed {
    static let chunkFrames = 1024
    let rate: Double
    private var nextTicks: Double?
    private var sequence: UInt32 = 0
    private var coefficients: UnsafeMutablePointer<Float>
    private var preparedCaptureRate: Double
    private var left = [Float](repeating: 0, count: PageFeed.chunkFrames)
    private var right = [Float](repeating: 0, count: PageFeed.chunkFrames)

    init(rate: Double, captureRate: Double) {
        self.rate = rate
        preparedCaptureRate = captureRate
        coefficients = SincTable.shared(inputRate: captureRate, outputRate: rate).coefficients
    }

    /// Makes every chunk whose sound is already captured. Called often (every few ms) off the audio thread.
    func produce(from ring: CaptureRing, captureRate: Double, emit: (PageChunk) -> Void) {
        if captureRate != preparedCaptureRate {
            coefficients = SincTable.shared(inputRate: captureRate, outputRate: rate).coefficients
            preparedCaptureRate = captureRate
            nextTicks = nil
        }
        guard let position = ring.position() else { nextTicks = nil; return }
        let ticksPerFrame = HostTicks.perSecond / rate
        let chunkTicks = Double(Self.chunkFrames) * ticksPerFrame
        let step = ticksPerFrame / position.ticksPerFrame
        // The newest moment the interpolator can read, in host ticks.
        let newestIndex = Double(position.written - SincTable.halfTaps - 2)
        let newestTicks = position.anchorTicks + (newestIndex - Double(position.anchorIndex)) * position.ticksPerFrame
        // Fell behind what's stored, or the capture restarted: start again from the newest sound.
        if let next = nextTicks, !ring.readable(position.index(atTicks: next), position) { nextTicks = nil }
        if nextTicks == nil {
            let start = newestTicks - chunkTicks
            guard ring.readable(position.index(atTicks: start), position) else { return }  // not enough sound yet
            nextTicks = start
        }
        while var ticks = nextTicks, ticks + chunkTicks <= newestTicks {
            let x0 = position.index(atTicks: ticks)
            for frame in 0..<Self.chunkFrames {
                var l: Float = 0, r: Float = 0
                ring.interpolate(x0 + Double(frame) * step, coefficients, l: &l, r: &r)
                left[frame] = l
                right[frame] = r
            }
            emit(PageChunk(left: left, right: right, startMs: ticks / HostTicks.perMs, rate: rate, sequence: sequence))
            sequence &+= 1
            ticks += chunkTicks
            nextTicks = ticks
        }
    }
}

/// Runs the feeds the connected pages need, every 10 ms while one plays, on its own queue (not the audio
/// thread). A chunk is 21 ms of sound and each run makes every chunk that's ready, so this adds at most
/// 10 ms before a chunk leaves (every 5 ms made twice the wake-ups for 5 ms less).
final class PageFeeds {
    private let queue = DispatchQueue(label: "soundmaxxing.feeds", qos: .userInteractive)
    private var feeds: [Double: PageFeed] = [:]
    private var timer: DispatchSourceTimer?
    private weak var engine: PlaybackEngine?
    /// Called on the feeds' queue with each chunk.
    var onChunk: ((PageChunk) -> Void)?

    func attach(_ engine: PlaybackEngine) { self.engine = engine }

    /// The sample rates pages want right now (an empty set stops the work).
    func setRates(_ rates: Set<Double>) {
        queue.async {
            for rate in self.feeds.keys where !rates.contains(rate) { self.feeds[rate] = nil }
            if rates.isEmpty {
                self.timer?.cancel()
                self.timer = nil
                return
            }
            guard let engine = self.engine else { return }
            for rate in rates where self.feeds[rate] == nil { self.feeds[rate] = PageFeed(rate: rate, captureRate: engine.capture.rate) }
            guard self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    private func tick() {
        guard let engine, engine.isRunning else { return }
        for feed in feeds.values {
            feed.produce(from: engine.ring, captureRate: engine.capture.rate) { onChunk?($0) }
        }
    }
}

/// One chunk of a feed, encoded at most once for each quality a page needs (on the server's queue).
final class PageChunk {
    let left: [Float]
    let right: [Float]
    let startMs: Double
    let rate: Double
    let sequence: UInt32
    private var cache: [Int: Data] = [:]

    init(left: [Float], right: [Float], startMs: Double, rate: Double, sequence: UInt32) {
        self.left = left
        self.right = right
        self.startMs = startMs
        self.rate = rate
        self.sequence = sequence
    }

    /// `shift` bits fewer than 16 (0 = full quality).
    func encoded(shift: Int) -> Data {
        if let data = cache[shift] { return data }
        let data = PageAudio.encode(left: left, right: right, startMs: startMs, rate: rate, sequence: sequence, shift: shift)
        cache[shift] = data
        return data
    }
}

/// The audio message format (version 2). A 20-byte little-endian header, then the samples:
///
///     0  UInt8    format: 1 = 16-bit PCM, interleaved; 2 = lossless (see `Lossless`)
///     1  UInt8    channels (low 4 bits, 2) and, for format 2, the bits removed (high 4 bits)
///     2  UInt16   frames
///     4  UInt32   sample rate
///     8  Float64  Mac time of the first frame, ms
///     16 UInt32   sequence number
enum PageAudio {
    static let headerSize = 20

    static func encode(left: [Float], right: [Float], startMs: Double, rate: Double, sequence: UInt32, shift: Int = 0) -> Data {
        let frames = left.count
        var pcmLeft = [Int32](repeating: 0, count: frames), pcmRight = [Int32](repeating: 0, count: frames)
        var noise: UInt32 = 0x9E37_79B9 ^ sequence
        func dither() -> Float {
            // Triangular (TPDF) dither of one step, so fewer bits sound like a little hiss, not grit.
            noise ^= noise << 13; noise ^= noise >> 17; noise ^= noise << 5
            let a = Float(noise & 0xFFFF) / 65536
            noise ^= noise << 13; noise ^= noise >> 17; noise ^= noise << 5
            return a - Float(noise & 0xFFFF) / 65536
        }
        let step = Float(1 << shift)
        let limit = Int32(32767 >> shift)
        for i in 0..<frames {
            if shift == 0 {
                pcmLeft[i] = int16(left[i])
                pcmRight[i] = int16(right[i])
            } else {
                pcmLeft[i] = max(-limit - 1, min(limit, Int32((scaled(left[i]) / step + dither()).rounded())))
                pcmRight[i] = max(-limit - 1, min(limit, Int32((scaled(right[i]) / step + dither()).rounded())))
            }
        }
        let packed = Lossless.encode(left: pcmLeft, right: pcmRight)
        var data = Data(count: headerSize)
        let lossless = packed.count < frames * 4
        data.withUnsafeMutableBytes { header in
            header.storeBytes(of: UInt8(lossless ? 2 : 1), toByteOffset: 0, as: UInt8.self)
            header.storeBytes(of: UInt8(2 | (lossless ? shift << 4 : 0)), toByteOffset: 1, as: UInt8.self)
            header.storeBytes(of: UInt16(frames).littleEndian, toByteOffset: 2, as: UInt16.self)
            header.storeBytes(of: UInt32(rate.rounded()).littleEndian, toByteOffset: 4, as: UInt32.self)
            header.storeBytes(of: startMs.bitPattern.littleEndian, toByteOffset: 8, as: UInt64.self)
            header.storeBytes(of: sequence.littleEndian, toByteOffset: 16, as: UInt32.self)
        }
        if lossless {
            data.append(packed)
        } else {
            var pcm = [Int16](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                pcm[2 * i] = Int16(clamping: pcmLeft[i] << shift)
                pcm[2 * i + 1] = Int16(clamping: pcmRight[i] << shift)
            }
            pcm.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        }
        return data
    }

    @inline(__always) private static func scaled(_ value: Float) -> Float {
        value.isFinite ? max(-1, min(1, value)) * 32767 : 0
    }

    @inline(__always) private static func int16(_ value: Float) -> Int32 { Int32(scaled(value).rounded()) }
}

/// Lossless compression of 16-bit stereo, in the style of FLAC: mid/side channels, a fixed predictor
/// (order 0, 1 or 2, whichever leaves the smallest residuals) and Rice codes in blocks of 256 samples.
/// Music typically shrinks to 50-70% of its size; silence to almost nothing.
///
/// Per channel (mid, then side), bit by bit, most significant first:
///   2 bits predictor order, then `order` warm-up samples as 32-bit two's complement, then for each block
///   of 256 residuals: a 5-bit Rice parameter k, then each residual zigzag-coded as (value >> k) zeros,
///   a one, and the k low bits. Each channel ends on a byte boundary.
/// Decoding: mid = (mid << 1) | (side & 1); left = (mid + side) >> 1; right = (mid - side) >> 1.
enum Lossless {
    static let blockSize = 256

    static func encode(left: [Int32], right: [Int32]) -> Data {
        let n = left.count
        var mid = [Int32](repeating: 0, count: n), side = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            mid[i] = (left[i] + right[i]) >> 1
            side[i] = left[i] - right[i]
        }
        var writer = BitWriter()
        writer.reserve(n * 4)
        encodeChannel(mid, &writer)
        encodeChannel(side, &writer)
        return writer.data
    }

    private static func encodeChannel(_ s: [Int32], _ w: inout BitWriter) {
        let n = s.count
        // Pick the predictor with the smallest residuals.
        var sums = [Int64](repeating: 0, count: 3)
        for i in 2..<max(n, 2) {
            sums[0] += Int64(abs(s[i]))
            sums[1] += Int64(abs(s[i] - s[i - 1]))
            sums[2] += Int64(abs(s[i] - 2 * s[i - 1] + s[i - 2]))
        }
        let order = n >= 2 ? (0..<3).min { sums[$0] < sums[$1] }! : 0
        w.write(UInt32(order), bits: 2)
        for i in 0..<order { w.write(UInt32(bitPattern: s[i]), bits: 32) }
        var residuals = [UInt32](repeating: 0, count: max(0, n - order))
        for i in order..<n {
            let e: Int32
            switch order {
            case 0: e = s[i]
            case 1: e = s[i] - s[i - 1]
            default: e = s[i] - 2 * s[i - 1] + s[i - 2]
            }
            residuals[i - order] = UInt32(bitPattern: (e << 1) ^ (e >> 31))
        }
        var start = 0
        while start < residuals.count {
            let end = min(start + blockSize, residuals.count)
            var total: UInt64 = 0
            for i in start..<end { total += UInt64(residuals[i]) }
            let mean = total / UInt64(end - start)
            var k = 0
            while k < 30 && (UInt64(1) << UInt64(k + 1)) <= mean { k += 1 }
            w.write(UInt32(k), bits: 5)
            for i in start..<end {
                let u = residuals[i]
                w.writeZeros(Int(u >> UInt32(k)))
                w.write(1, bits: 1)
                if k > 0 { w.write(u & ((1 << UInt32(k)) - 1), bits: k) }
            }
            start = end
        }
        w.alignToByte()
    }
}

struct BitWriter {
    private(set) var data = Data()
    private var accumulator: UInt64 = 0
    private var count = 0

    mutating func reserve(_ bytes: Int) { data.reserveCapacity(bytes) }

    mutating func write(_ value: UInt32, bits: Int) {
        guard bits > 0 else { return }
        accumulator = (accumulator << UInt64(bits)) | UInt64(bits == 32 ? value : value & ((1 << UInt32(bits)) - 1))
        count += bits
        while count >= 8 {
            count -= 8
            data.append(UInt8(truncatingIfNeeded: accumulator >> UInt64(count)))
        }
    }

    mutating func writeZeros(_ n: Int) {
        var left = n
        while left > 0 {
            let chunk = min(left, 24)
            write(0, bits: chunk)
            left -= chunk
        }
    }

    mutating func alignToByte() {
        if count > 0 { write(0, bits: 8 - count) }
    }
}
