import Accelerate
import AVFoundation
import CoreML
import CSpectral
import Foundation

/// Splits 44.1 kHz stereo audio into vocals, drums, bass and other.
///
/// One instance holds one loaded model. Call it from one thread at a time.
public final class StemSeparator {
    /// Order of the stems in every result.
    public static let stems = ["vocals", "drums", "bass", "other"]
    public static let sampleRate = 44_100.0
    /// Frames the model sees at once (6 s).
    public static let windowFrames = 264_600
    /// Real audio the caller supplies on each side of a single window (0.5 s).
    public static let marginFrames = 22_050
    /// Frames returned for a single window (5 s).
    public static let resultFrames = windowFrames - 2 * marginFrames

    private let count = StemSeparator.windowFrames
    private let frames = 262
    /// Discarded at the start of each window of a song. The model separates a sound badly
    /// when it has not seen the onset.
    private let lead = 22_050
    private let trail = 5_512
    /// Cross-fade between neighbouring windows.
    private let overlap = 1_024
    private var hopFrames: Int { count - lead - trail }

    private let model: MLModel
    private let lock = NSLock()
    /// Synthesis output: left then right plane, for each stem.
    private var pcm: [Float]
    private lazy var desk = Result { try Window(count: count, frames: frames) }

    /// Loads a compiled model (`.mlmodelc`).
    public init(modelURL: URL) throws {
        pcm = [Float](repeating: 0, count: 8 * count)
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: modelURL, configuration: config)
    }

    /// Runs one silent window, so that the first real request is not slow.
    public func warmUp() throws {
        let window = try desk.get()
        try autoreleasepool {
            try analyze(window)
            try restore(window, predict(window), keep: 0..<0) { _, _, _ in }
        }
    }

    // MARK: - One window

    /// Separates `windowFrames` interleaved stereo frames and returns the middle `resultFrames` of
    /// each stem, one stem after the other, interleaved.
    ///
    /// Fill the margins with the real neighbouring audio. Use silence only beyond the ends of the
    /// song: a window that is mostly silence separates badly.
    public func separateWindow(_ input: UnsafeBufferPointer<Float>) throws -> [Float] {
        guard input.count == 2 * count else {
            throw StemError.invalidRequest("A window is \(count) interleaved stereo Float32 frames.")
        }
        let window = try desk.get(), n = StemSeparator.resultFrames, edge = StemSeparator.marginFrames
        for i in 0..<count {
            window.mix[i] = input[2 * i]
            window.mix[count + i] = input[2 * i + 1]
        }
        var out = [Float](repeating: 0, count: 4 * 2 * n)
        try autoreleasepool {
            try analyze(window)
            try restore(window, predict(window), keep: edge ..< edge + n) { stem, left, right in
                out.withUnsafeMutableBufferPointer {
                    let stereo = $0.baseAddress! + 2 * stem * n
                    vDSP_mmov(left.baseAddress!, stereo, 1, vDSP_Length(n), 1, 2)
                    vDSP_mmov(right.baseAddress!, stereo + 1, 1, vDSP_Length(n), 1, 2)
                }
            }
        }
        return out
    }

    // MARK: - Whole file

    /// Writes `NAME-vocals.wav`, `-drums`, `-bass` and `-other` (16-bit) into `folder`.
    ///
    /// Never overwrites. If it fails, it removes the files it started.
    /// - Parameters:
    ///   - onFirstWindow: called once the first 5.4 s of every stem have been handed to the writers.
    ///   - betweenWindows: called while the model is idle; may call `separateWindow`, or throw to cancel.
    /// - Returns: the path of each stem.
    @discardableResult
    public func separateFile(_ source: URL, into folder: URL, name: String,
                             onFirstWindow: () -> Void = {},
                             betweenWindows: () throws -> Void = {}) throws -> [String: URL] {
        guard let file = try? AVAudioFile(forReading: source) else { throw StemError.unreadable(source.path) }
        let format = file.processingFormat
        guard format.sampleRate == StemSeparator.sampleRate, format.channelCount == 2 else {
            throw StemError.unsupportedAudio("\(Int(format.sampleRate)) Hz, \(format.channelCount) channel(s)")
        }
        guard file.length > 0 else { throw StemError.emptyAudio }
        let paths = StemSeparator.stems.map { folder.appendingPathComponent("\(name)-\($0).wav") }
        if let taken = paths.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            throw StemError.outputExists(taken.path)
        }
        do {
            try render(file, to: paths, onFirstWindow: onFirstWindow, betweenWindows: betweenWindows)
        } catch {
            paths.forEach { try? FileManager.default.removeItem(at: $0) }
            throw error
        }
        return Dictionary(uniqueKeysWithValues: zip(StemSeparator.stems, paths))
    }

    private func render(_ file: AVAudioFile, to paths: [URL], onFirstWindow: () -> Void,
                        betweenWindows: () throws -> Void) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: StemSeparator.sampleRate,
                                       AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        var writers = try paths.map {
            try AVAudioFile(forWriting: $0, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(count)),
              let channels = readBuffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: writers[0].processingFormat, frameCapacity: UInt32(hopFrames)),
              let dest = out.floatChannelData else { throw StemError.processing("Could not allocate audio buffers.") }

        // While the GPU predicts one window, the CPU restores and writes the previous one.
        let gpu = DispatchQueue(label: "compact-stems.predict")
        defer { gpu.sync {} }
        var spare = [try Window(count: count, frames: frames), try Window(count: count, frames: frames)]
        // Tail of the previous window: left then right, for each stem.
        var joint = [[Float]](repeating: [Float](repeating: 0, count: overlap), count: 8)
        var offset: Int64 = 0
        var running: Window?
        while offset < file.length || running != nil {
            try autoreleasepool {
                var next: Window?
                if offset < file.length {
                    let window = spare.removeLast()
                    window.start = offset
                    window.origin = offset - Int64(lead)
                    offset += Int64(hopFrames)
                    if offset >= file.length {
                        // Long silence spoils a window, so slide the last one back over real audio.
                        window.origin = max(-Int64(lead), file.length - Int64(count))
                    }
                    try load(file, readBuffer, channels, into: window)
                    try analyze(window)
                    next = window
                }
                let done = try running.map { ($0, try $0.wait()) }
                try betweenWindows()
                next?.start(on: gpu) { try self.predict($0) }
                running = next
                guard let done else { return }
                let start = done.0.start, at = Int(start - done.0.origin)
                let n = Int(min(Int64(hopFrames), file.length - start))
                out.frameLength = UInt32(n)
                let keep = at ..< at + n + (start + Int64(n) < file.length ? overlap : 0)
                try restore(done.0, done.1, keep: keep) { stem, left, right in
                    for (side, samples) in [left, right].enumerated() {
                        dest[side].update(from: samples.baseAddress!, count: n)
                        if start > 0 {
                            for k in 0..<min(overlap, n) {
                                let old = 1 - Float(k + 1) / Float(overlap + 1)
                                dest[side][k] += old * (joint[2 * stem + side][k] - dest[side][k])
                            }
                        }
                        joint[2 * stem + side] = Array(samples[n...])
                    }
                    try writers[stem].write(from: out)
                }
                spare.append(done.0)
                if start == 0 { onFirstWindow() }
                try betweenWindows()
            }
        }
        writers.removeAll() // closes the files
    }

    private func load(_ file: AVAudioFile, _ buffer: AVAudioPCMBuffer,
                      _ channels: UnsafePointer<UnsafeMutablePointer<Float>>, into window: Window) throws {
        let prefix = Int(max(0, -window.origin)), begin = max(0, window.origin)
        let n = min(count - prefix, Int(file.length - begin))
        file.framePosition = begin
        try file.read(into: buffer, frameCount: UInt32(n))
        guard buffer.frameLength == UInt32(n) else { throw StemError.processing("The input ended early.") }
        window.mix.withUnsafeMutableBufferPointer {
            $0.update(repeating: 0)
            for side in 0..<2 {
                $0.baseAddress!.advanced(by: side * count + prefix).update(from: channels[side], count: n)
            }
        }
    }

    // MARK: - Steps

    /// Work area for one window, reused so that large buffers are not reallocated.
    private final class Window: @unchecked Sendable {
        /// Where in the song the window begins, and where its output begins.
        var origin: Int64 = 0, start: Int64 = 0
        /// Left plane, then right plane.
        var mix: [Float]
        let spectral: MLMultiArray
        private let done = DispatchSemaphore(value: 0)
        private var result: Result<MLFeatureProvider, Error>?

        init(count: Int, frames: Int) throws {
            mix = [Float](repeating: 0, count: 2 * count)
            spectral = try MLMultiArray(shape: [1, 4, 2048, NSNumber(value: frames)], dataType: .float32)
        }

        func start(on queue: DispatchQueue, _ predict: @escaping (Window) throws -> MLFeatureProvider) {
            queue.async {
                self.result = Result { try autoreleasepool { try predict(self) } }
                self.done.signal()
            }
        }

        func wait() throws -> MLFeatureProvider {
            done.wait()
            defer { result = nil }
            return try result!.get()
        }
    }

    private func analyze(_ window: Window) throws {
        let made = window.mix.withUnsafeBufferPointer {
            csAnalyze($0.baseAddress!, Int32(count), window.spectral.dataPointer.assumingMemoryBound(to: Float.self))
        }
        guard made == frames else { throw StemError.processing("Spectral analysis failed.") }
    }

    private func predict(_ window: Window) throws -> MLFeatureProvider {
        let features = try MLDictionaryFeatureProvider(dictionary: ["spectral_input": window.spectral])
        return try lock.withLock { try model.prediction(from: features) }
    }

    /// Turns the predicted masks back into audio and hands over the `keep` range of each stem.
    private func restore(_ window: Window, _ result: MLFeatureProvider, keep: Range<Int>,
                         _ use: (Int, UnsafeBufferPointer<Float>, UnsafeBufferPointer<Float>) throws -> Void) throws {
        let n = count
        // The model predicts vocals, drums and bass. The fourth stem is what remains of the mix.
        guard let gains = result.featureValue(for: "gains")?.multiArrayValue,
              let low = result.featureValue(for: "low_gains")?.multiArrayValue,
              gains.dataType == .float16, low.dataType == .float16,
              gains.shape.map(\.intValue) == [1, 6, 2048, frames],
              low.shape.count == 4, low.shape[1].intValue == 6, low.shape[3].intValue == frames,
              gains.strides[3].intValue == 1, low.strides[3].intValue == 1 else { throw StemError.unexpectedModel }
        let restored = pcm.withUnsafeMutableBufferPointer { out in
            gains.withUnsafeBytes { g in
                low.withUnsafeBytes { l in
                    csSynthesize(window.spectral.dataPointer.assumingMemoryBound(to: Float.self),
                                 g.baseAddress!.assumingMemoryBound(to: UInt16.self), gains.strides[1].intValue, gains.strides[2].intValue,
                                 l.baseAddress!.assumingMemoryBound(to: UInt16.self), low.strides[1].intValue, low.strides[2].intValue,
                                 Int32(low.shape[2].intValue), Int32(n), Int32(keep.lowerBound), Int32(keep.upperBound), out.baseAddress!, 3)
                }
            }
        }
        let status = window.mix.withUnsafeBufferPointer { input in
            pcm.withUnsafeMutableBufferPointer { csFinishResidual(input.baseAddress!, Int32(n), $0.baseAddress!) }
        }
        guard restored == frames, status == 0 else { throw StemError.processing("Spectral synthesis failed.") }
        try pcm.withUnsafeBufferPointer { all in
            for stem in 0..<4 {
                let l = 2 * stem * n, r = l + n
                let left = UnsafeBufferPointer(rebasing: all[l + keep.lowerBound ..< l + keep.upperBound])
                let right = UnsafeBufferPointer(rebasing: all[r + keep.lowerBound ..< r + keep.upperBound])
                guard left.allSatisfy(\.isFinite), right.allSatisfy(\.isFinite) else {
                    throw StemError.processing("The model produced invalid samples.")
                }
                try use(stem, left, right)
            }
        }
    }
}
