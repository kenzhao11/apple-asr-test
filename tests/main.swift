import Foundation

func fail(_ message: String) -> Never { fputs("ASSERTION FAILED: \(message)\n", stderr); fflush(stderr); exit(1) }
func check(_ condition: Bool, _ message: String) { if !condition { fail(message) } }
func report(_ message: String) { print(message); fflush(stdout) }

func readWav(_ path: String) throws -> [Float] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard data.count > 44, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else { throw NSError(domain: "test", code: 1) }
    var cursor = 12; var sampleRate: UInt32 = 0; var channels: UInt16 = 0; var bits: UInt16 = 0; var pcm = Data()
    while cursor + 8 <= data.count {
        let chunk = data[cursor..<cursor+4]
        let size = Int(data[cursor+4]) | Int(data[cursor+5]) << 8 | Int(data[cursor+6]) << 16 | Int(data[cursor+7]) << 24
        let begin = cursor + 8; guard size >= 0 && begin + size <= data.count else { break }
        if chunk == Data("fmt ".utf8), size >= 16 {
            channels = UInt16(data[begin+2]) | UInt16(data[begin+3]) << 8
            sampleRate = UInt32(data[begin+4]) | UInt32(data[begin+5]) << 8 | UInt32(data[begin+6]) << 16 | UInt32(data[begin+7]) << 24
            bits = UInt16(data[begin+14]) | UInt16(data[begin+15]) << 8
        } else if chunk == Data("data".utf8) { pcm = Data(data[begin..<begin+size]) }
        cursor = begin + size + (size & 1)
    }
    guard sampleRate == 16_000 && channels == 1 && bits == 16 && pcm.count % 2 == 0 else { throw NSError(domain: "test", code: 2) }
    return stride(from: 0, to: pcm.count, by: 2).map { i in Float(Int16(bitPattern: UInt16(pcm[i]) | UInt16(pcm[i+1]) << 8)) / 32768 }
}
func noise(_ count: Int) -> [Float] {
    var value: UInt64 = 0x4f1bbcdc
    return (0..<count).map { _ in value = value &* 2862933555777941757 &+ 3037000493; return Float((Double((value >> 33) & 65535) / 32767.5 - 1) * 0.00316227766) }
}
func composite(_ sentence: [Float]) -> [Float] { noise(24_000) + sentence + Array(repeating: 0, count: 8_000) + sentence + Array(repeating: 0, count: 32_000) }
func roomComposite(_ sentence: [Float]) -> ([Float], Double) {
    var source = Array(repeating: Float(0), count: 24_000) + sentence + Array(repeating: Float(0), count: 8_000) + sentence + Array(repeating: Float(0), count: 48_000)
    var state: UInt64 = 0x4f1bbcdc
    for i in source.indices {
        state = state &* 2862933555777941757 &+ 3037000493
        let uniform = Double((state >> 33) & 65535) / 32767.5 - 1
        source[i] += Float(uniform * 0.0005011872 * 1.7320508)
    }
    for start in stride(from: 0, to: source.count, by: 11_200) {
        let end = min(source.count, start + 640)
        for i in start..<end {
            state = state &* 2862933555777941757 &+ 3037000493
            let uniform = Double((state >> 33) & 65535) / 32767.5 - 1
            source[i] += Float(uniform * 0.0012589254 * 1.7320508)
        }
    }
    return (source, Double(24_000 + sentence.count + 8_000 + sentence.count) / 16_000)
}
func sliceMatches(_ actual: [Float], source: [Float], startTime: Double) -> Bool {
    let start = Int((startTime * 16_000).rounded())
    guard start >= 0, start + actual.count <= source.count else { return false }
    return zip(actual, source[start..<(start + actual.count)]).allSatisfy { $0.bitPattern == $1.bitPattern }
}
func describe(_ segments: [SegmenterOutput]) -> String { segments.map { "start=\(String(format: "%.3f", $0.startTime)),end=\(String(format: "%.3f", $0.endTime)),samples=\($0.samples.count)" }.joined(separator: ";") }

func checkSentence(_ title: String, _ sentence: [Float], endRange: ClosedRange<Double>) {
    let source = composite(sentence)
    var core = SegmenterCore(); var one = core.ingest(source, silenceMs: 1000)
    if one.isEmpty { one += core.finishPending() }
    check(one.count == 1, "\(title) 1000ms expected 1 segment, got \(one.count)")
    let segment = one[0]
    check((1.28...1.32).contains(segment.startTime), "\(title) startTime expected 1.28..1.32, got \(segment.startTime)")
    check(sliceMatches(segment.samples, source: source, startTime: segment.startTime), "\(title) segment samples are not contiguous source slice")
    check(endRange.contains(segment.endTime), "\(title) endTime out of range: \(segment.endTime)")
    report("Segmenter PASS \(title) 1000ms: count=\(one.count), start=\(String(format: "%.3f", segment.startTime))s, end=\(String(format: "%.3f", segment.endTime))s, samples=\(segment.samples.count), contiguous=true")
    for threshold in [600, 800] {
        var probe = SegmenterCore(); var parts = probe.ingest(source, silenceMs: threshold)
        if parts.isEmpty { parts += probe.finishPending() }
        report("Segmenter OBSERVE \(title) \(threshold)ms: count=\(parts.count), cuts=[\(describe(parts))]")
    }
    let (roomSource, expectedEnd) = roomComposite(sentence)
    var roomCore = SegmenterCore()
    let roomParts = roomCore.ingest(roomSource, silenceMs: 1000)
    let pendingRoomParts = roomCore.finishPending()
    check(roomParts.count == 1 && pendingRoomParts.isEmpty, "\(title) room-noise 1000ms expected one automatic segment, got \(roomParts.count) automatic and \(pendingRoomParts.count) pending")
    check(roomParts[0].endTime - roomParts[0].startTime < 15, "\(title) room-noise hit max-duration cap")
    check((expectedEnd - 0.5...expectedEnd + 0.3).contains(roomParts[0].endTime), "\(title) room-noise end expected around \(expectedEnd), got \(roomParts[0].endTime)")
    report("Segmenter PASS \(title) room-noise 1000ms: count=\(roomParts.count), expected_sentence_end=\(String(format: "%.3f", expectedEnd))s, end=\(String(format: "%.3f", roomParts[0].endTime))s")
}

let args = CommandLine.arguments
check(args.count == 3, "usage: tests <zh wav> <en wav>")
let zh = try readWav(args[1]); let en = try readWav(args[2])
checkSentence("zh_01.mp3", zh, endRange: 13.94...14.14)
checkSentence("en_01.mp3", en, endRange: 11.48...11.68)

var pausedCore = SegmenterCore()
let preNoise = noise(24_000)
let excludedSpeech = Array(zh.prefix(32_000))
let resumeNoise = noise(8_000)
let tail = Array(repeating: Float(0), count: 32_000)
let pauseSource = preNoise + excludedSpeech + resumeNoise + zh + tail
_ = pausedCore.ingest(preNoise, silenceMs: 1000)
pausedCore.pause()
_ = pausedCore.ingest(excludedSpeech, silenceMs: 1000)
pausedCore.resume()
_ = pausedCore.ingest(resumeNoise, silenceMs: 1000)
var pausedOutput = pausedCore.ingest(zh + tail, silenceMs: 1000)
if pausedOutput.isEmpty { pausedOutput += pausedCore.finishPending() }
check(pausedOutput.count == 1, "paused input should yield exactly one segment, got \(pausedOutput.count)")
let pausedSegment = pausedOutput[0]
check((3.78...3.82).contains(pausedSegment.startTime), "paused startTime expected 3.78..3.82, got \(pausedSegment.startTime)")
check(sliceMatches(pausedSegment.samples, source: pauseSource, startTime: pausedSegment.startTime), "paused segment contains dropped paused speech or discontinuous samples")
report("Segmenter PASS pause: count=\(pausedOutput.count), start=\(String(format: "%.3f", pausedSegment.startTime))s, end=\(String(format: "%.3f", pausedSegment.endTime))s, samples=\(pausedSegment.samples.count), contiguous=true, paused_audio_excluded=true")

let mixed = "你好，could you help? 谢谢🙂"; let bytes = Array(mixed.utf8)
for width in [1, 2] {
    var decoder = UTF8StreamDecoder()
    for offset in stride(from: 0, to: bytes.count, by: width) { _ = decoder.append(Array(bytes[offset..<min(offset + width, bytes.count)])) }
    check(decoder.finish() == mixed, "UTF-8 \(width)-byte chunks")
}
var randomState: UInt64 = 0x12345678; var random = UTF8StreamDecoder(); var offset = 0
while offset < bytes.count {
    randomState = randomState &* 6364136223846793005 &+ 1
    let width = Int((randomState >> 32) % 4) + 1
    _ = random.append(Array(bytes[offset..<min(offset + width, bytes.count)])); offset += width
}
check(random.finish() == mixed, "UTF-8 deterministic random chunks")
report("UTF8 PASS: 1-byte, 2-byte, random chunks -> \(mixed)")
report("ALL ASSERTIONS PASSED")
