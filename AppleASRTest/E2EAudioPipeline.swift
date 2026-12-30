import Foundation

struct E2ESegment: Sendable {
    let samples: [Float]
    let endTime: TimeInterval
    let tooShort: Bool
}

actor E2EAudioPipeline {
    private var core = SegmenterCore()
    func reset() { core.reset() }
    func setPaused(_ value: Bool) { if value { core.pause() } else { core.resume() } }
    func ingest(_ input: [Float], silenceMs: Int) -> [E2ESegment] {
        core.ingest(input, silenceMs: silenceMs).map { E2ESegment(samples: $0.samples, endTime: $0.endTime, tooShort: $0.tooShort) }
    }
    func currentElapsedSamples() -> Int64 { core.elapsedSamples }
    func finishPending() -> [E2ESegment] {
        core.finishPending().map { E2ESegment(samples: $0.samples, endTime: $0.endTime, tooShort: $0.tooShort) }
    }
}
