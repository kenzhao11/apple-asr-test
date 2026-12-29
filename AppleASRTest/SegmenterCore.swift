import Foundation

struct SegmenterOutput {
    let samples: [Float]
    let startTime: Double
    let endTime: Double
    let tooShort: Bool
}

struct SegmenterCore {
    private(set) var elapsedSamples: Int64 = 0
    private var noiseFrames: [Double] = []
    private var preRoll: [Float] = []
    private var active: [Float] = []
    private var opened = false
    private var highFrames = 0
    private var startTime: Double = 0
    private var lastVoicedEnd: Double = 0
    private var silenceStart: Double?
    private var warmupCount = 0
    private var noiseReady = false
    private var paused = false
    private let frameSize = 320
    private let preRollSize = 4_800
    private let maxSize = 240_000

    mutating func reset() {
        elapsedSamples = 0; noiseFrames.removeAll(); preRoll.removeAll(); active.removeAll()
        opened = false; highFrames = 0; startTime = 0; lastVoicedEnd = 0; silenceStart = nil; warmupCount = 0; noiseReady = false; paused = false
    }
    mutating func pauseAndReset() { reset(); paused = true }
    mutating func resume() { paused = false; noiseFrames.removeAll(); preRoll.removeAll(); active.removeAll(); opened = false; highFrames = 0; silenceStart = nil; warmupCount = 0 }

    mutating func ingest(_ input: [Float], silenceMs: Int) -> [SegmenterOutput] {
        guard !paused else { return [] }
        var result: [SegmenterOutput] = []; var offset = 0
        while offset < input.count {
            let n = min(frameSize, input.count - offset)
            let frame = Array(input[offset..<(offset + n)])
            offset += n; elapsedSamples += Int64(n)
            let frameStart = Double(elapsedSamples - Int64(n)) / 16_000
            let frameEnd = Double(elapsedSamples) / 16_000
            let rms = sqrt(frame.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, n)))
            let db = 20 * log10(max(rms, 0.00001))
            if !opened {
                if !noiseReady { noiseFrames.append(db); warmupCount += 1; if warmupCount >= 50 { noiseReady = true } }
                else if db < noiseFloor + 6 { addNoise(db) }
                preRoll.append(contentsOf: frame)
                if preRoll.count > preRollSize { preRoll.removeFirst(preRoll.count - preRollSize) }
                if db >= noiseFloor + 10 {
                    highFrames += 1
                    if highFrames >= 8 {
                        opened = true
                        let preSpeechCount = max(0, preRoll.count - highFrames * frameSize)
                        active = Array(preRoll.prefix(preSpeechCount))
                        active.append(contentsOf: frame)
                        startTime = max(0, frameEnd - Double(preSpeechCount + n) / 16_000)
                        preRoll.removeAll(keepingCapacity: true); lastVoicedEnd = frameEnd; silenceStart = nil
                    }
                } else { highFrames = 0 }
                continue
            }
            active.append(contentsOf: frame)
            if db >= noiseFloor + 6 { lastVoicedEnd = frameEnd; silenceStart = nil }
            else if silenceStart == nil { silenceStart = frameStart }
            if let silenceStart, frameEnd - lastVoicedEnd >= Double(silenceMs) / 1_000 {
                result.append(finish(end: silenceStart)); continue
            }
            if active.count >= maxSize { result.append(finish(end: frameStart)) }
        }
        return result
    }

    mutating func finishPending() -> [SegmenterOutput] {
        guard opened, !active.isEmpty else { return [] }
        return [finish(end: lastVoicedEnd)]
    }
    private var noiseFloor: Double {
        guard !noiseFrames.isEmpty else { return -50 }
        let sorted = noiseFrames.sorted()
        return sorted[min(sorted.count - 1, sorted.count / 5)]
    }
    private mutating func addNoise(_ value: Double) { noiseFrames.append(value); if noiseFrames.count > 150 { noiseFrames.removeFirst() } }
    private mutating func finish(end: Double) -> SegmenterOutput {
        var samples = active
        let trailing = max(0, Int((Double(samples.count) / 16_000 - max(0, end - startTime)) * 16_000))
        if trailing > 0 && trailing < samples.count { samples.removeLast(trailing) }
        let duration = max(0, end - startTime)
        let output = SegmenterOutput(samples: samples, startTime: startTime, endTime: end, tooShort: duration < 0.3)
        opened = false; active.removeAll(keepingCapacity: true); preRoll.removeAll(keepingCapacity: true)
        highFrames = 0; silenceStart = nil; startTime = 0
        return output
    }
}
