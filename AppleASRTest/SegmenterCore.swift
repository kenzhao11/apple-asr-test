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
    private var referenceBins: [Int] = Array(repeating: 0, count: 241)
    private var referenceFrameCount = 0
    private var voicedRun = 0
    private let voiceMarginDb = 30.0
    private let voicedRunRequired = 3
    private var warmupCount = 0
    private var noiseReady = false
    private var paused = false
    private let frameSize = 320
    private let preRollSize = 7_360
    private let maxSize = 240_000

    mutating func reset() {
        elapsedSamples = 0; noiseFrames.removeAll(); preRoll.removeAll(); active.removeAll()
        opened = false; highFrames = 0; startTime = 0; lastVoicedEnd = 0; silenceStart = nil; referenceBins = Array(repeating: 0, count: 241); referenceFrameCount = 0; voicedRun = 0; activeFrameHistory.removeAll(); warmupCount = 0; noiseReady = false; paused = false
    }
    mutating func pause() { paused = true; preRoll.removeAll(keepingCapacity: true); active.removeAll(keepingCapacity: true); opened = false; highFrames = 0; silenceStart = nil; activeFrameHistory.removeAll(keepingCapacity: true); referenceBins = Array(repeating: 0, count: 241); referenceFrameCount = 0; voicedRun = 0 }
    mutating func resume() { paused = false; preRoll.removeAll(keepingCapacity: true); active.removeAll(keepingCapacity: true); opened = false; highFrames = 0; silenceStart = nil; activeFrameHistory.removeAll(keepingCapacity: true); referenceBins = Array(repeating: 0, count: 241); referenceFrameCount = 0; voicedRun = 0 }

    mutating func ingest(_ input: [Float], silenceMs: Int) -> [SegmenterOutput] {
        var result: [SegmenterOutput] = []; var offset = 0
        while offset < input.count {
            let n = min(frameSize, input.count - offset)
            let frame = Array(input[offset..<(offset + n)])
            offset += n; elapsedSamples += Int64(n)
            let frameStart = Double(elapsedSamples - Int64(n)) / 16_000
            let frameEnd = Double(elapsedSamples) / 16_000
            if paused { continue }
            let rms = sqrt(frame.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, n)))
            let db = 20 * log10(max(rms, 0.00001))
            if !opened {
                if !noiseReady { noiseFrames.append(db); warmupCount += 1; if warmupCount >= 50 { noiseReady = true } }
                else if db < noiseFloor + 6 { addNoise(db) }
                preRoll.append(contentsOf: frame)
                if preRoll.count > preRollSize { preRoll.removeFirst(preRoll.count - preRollSize) }
                if db >= noiseFloor + 10 {
                    highFrames += 1
                    activeFrameHistory.append(db)
                    if activeFrameHistory.count > 8 { activeFrameHistory.removeFirst() }
                    if highFrames >= 8 {
                        opened = true
                        referenceBins = Array(repeating: 0, count: 241); referenceFrameCount = 0; voicedRun = 0
                        for value in activeFrameHistory { addReference(value) }
                        active = preRoll
                        startTime = max(0, frameEnd - Double(preRoll.count) / 16_000)
                        preRoll.removeAll(keepingCapacity: true); lastVoicedEnd = frameEnd; silenceStart = nil
                    }
                } else { highFrames = 0; activeFrameHistory.removeAll(keepingCapacity: true) }
                continue
            }
            active.append(contentsOf: frame)
            addReference(db)
            let voiced = db >= max(noiseFloor + 6, referenceLevel - voiceMarginDb)
            if voiced { voicedRun += 1 } else { voicedRun = 0 }
            if voicedRun >= voicedRunRequired { lastVoicedEnd = frameEnd; silenceStart = nil }
            else if silenceStart == nil { silenceStart = frameStart }
            if frameEnd - lastVoicedEnd >= Double(silenceMs) / 1_000 {
                result.append(finish(end: lastVoicedEnd)); continue
            }
            if active.count >= maxSize { result.append(finish(end: frameStart)) }
        }
        return result
    }

    mutating func finishPending() -> [SegmenterOutput] {
        guard opened, !active.isEmpty else { return [] }
        return [finish(end: lastVoicedEnd)]
    }
    private var activeFrameHistory: [Double] = []
    private var referenceLevel: Double {
        guard referenceFrameCount > 0 else { return -50 }
        let target = Int(ceil(Double(referenceFrameCount) * 0.95)); var total = 0
        for index in referenceBins.indices { total += referenceBins[index]; if total >= target { return Double(index) * 0.5 - 120 } }
        return 0
    }
    private mutating func addReference(_ db: Double) {
        let index = min(240, max(0, Int(((db + 120) * 2).rounded())))
        referenceBins[index] += 1; referenceFrameCount += 1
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
        highFrames = 0; silenceStart = nil; startTime = 0; referenceBins = Array(repeating: 0, count: 241); referenceFrameCount = 0; voicedRun = 0
        return output
    }
}
