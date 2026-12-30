import Foundation

func fail(_ message: String) -> Never { fputs("ASSERTION FAILED: \(message)\n", stderr); fflush(stderr); exit(1) }
func check(_ condition: Bool, _ message: String) { if !condition { fail(message) } }
func report(_ message: String) { print(message); fflush(stdout) }

func readWav(_ path: String) throws -> [Float] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard data.count > 44, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else { throw NSError(domain: "test", code: 1) }
    var cursor = 12
    var sampleRate: UInt32 = 0; var channels: UInt16 = 0; var bits: UInt16 = 0; var pcm = Data()
    while cursor + 8 <= data.count {
        let chunk = data[cursor..<cursor+4]; let size = Int(data[cursor+4]) | Int(data[cursor+5]) << 8 | Int(data[cursor+6]) << 16 | Int(data[cursor+7]) << 24
        let begin = cursor + 8; guard size >= 0 && begin + size <= data.count else { break }
        if chunk == Data("fmt ".utf8), size >= 16 {
            channels = UInt16(data[begin+2]) | UInt16(data[begin+3]) << 8
            sampleRate = UInt32(data[begin+4]) | UInt32(data[begin+5]) << 8 | UInt32(data[begin+6]) << 16 | UInt32(data[begin+7]) << 24
            bits = UInt16(data[begin+14]) | UInt16(data[begin+15]) << 8
        } else if chunk == Data("data".utf8) { pcm = Data(data[begin..<begin+size]) }
        cursor = begin + size + (size & 1)
    }
    guard sampleRate == 16_000 && channels == 1 && bits == 16 && pcm.count % 2 == 0 else { throw NSError(domain: "test", code: 2) }
    return stride(from: 0, to: pcm.count, by: 2).map { i in
        let value = Int16(bitPattern: UInt16(pcm[i]) | UInt16(pcm[i+1]) << 8)
        return Float(value) / 32768
    }
}
func noise(_ count: Int) -> [Float] {
    var value: UInt64 = 0x4f1bbcdc
    return (0..<count).map { _ in value = value &* 2862933555777941757 &+ 3037000493; return Float((Double((value >> 33) & 65535) / 32767.5 - 1) * 0.00316227766) }
}
func makeComposite(_ sentence: [Float]) -> [Float] {
    noise(24_000) + sentence + Array(repeating: 0, count: 8_000) + sentence + Array(repeating: 0, count: 32_000)
}
func checkSegmenter(_ title: String, _ sentence: [Float]) {
    var segmenter = SegmenterCore()
    let composite = makeComposite(sentence)
    var outputs = segmenter.ingest(composite, silenceMs: 600)
    if outputs.isEmpty { outputs += segmenter.finishPending() }
    if outputs.count != 1 { report("Segmenter DEBUG \(title): segments=" + outputs.map { "start=\(String(format: "%.3f", $0.startTime)),end=\(String(format: "%.3f", $0.endTime)),samples=\($0.samples.count)" }.joined(separator: "; ")) }
    check(outputs.count == 1, "\(title): expected one segment, got \(outputs.count)")
    let result = outputs[0]
    let firstAudible = result.samples.enumerated().first(where: { abs($0.element) > 0.004 })?.offset ?? -1
    check(firstAudible >= 0 && firstAudible <= 5_000, "\(title): expected ~300ms preroll, audible offset=\(firstAudible)")
    check(result.endTime >= 1.5 + Double(sentence.count * 2 + 8_000) / 16_000 - 0.1, "\(title): end time not after second sentence")
    report("Segmenter PASS \(title): count=\(outputs.count), start=\(String(format: "%.3f", result.startTime))s, end=\(String(format: "%.3f", result.endTime))s, preroll_audible_offset=\(firstAudible) samples")
    var fast = SegmenterCore(); var fastResult = fast.ingest(composite, silenceMs: 400)
    if fastResult.isEmpty { fastResult += fast.finishPending() }
    report("Segmenter 400ms \(title): segment_count=\(fastResult.count) (print-only)")
}

let args = CommandLine.arguments
check(args.count == 3, "usage: tests <zh wav> <en wav>")
report("Loading fixture zh_01.mp3 -> 16k WAV")
checkSegmenter("zh_01.mp3", try readWav(args[1]))
report("Loading fixture en_01.mp3 -> 16k WAV")
checkSegmenter("en_01.mp3", try readWav(args[2]))

let mixed = "你好，could you help? 谢谢🙂"
let bytes = Array(mixed.utf8)
for width in [1, 2] {
    var decoder = UTF8StreamDecoder()
    for offset in stride(from: 0, to: bytes.count, by: width) { _ = decoder.append(Array(bytes[offset..<min(offset + width, bytes.count)])) }
    check(decoder.finish() == mixed, "UTF-8 \(width)-byte chunks")
}
var state: UInt64 = 0x12345678; var random = UTF8StreamDecoder(); var offset = 0
while offset < bytes.count {
    state = state &* 6364136223846793005 &+ 1
    let width = Int((state >> 32) % 4) + 1
    _ = random.append(Array(bytes[offset..<min(offset + width, bytes.count)])); offset += width
}
check(random.finish() == mixed, "UTF-8 deterministic random chunks")
report("UTF8 PASS: 1-byte, 2-byte, random chunks -> \(mixed)")
report("ALL ASSERTIONS PASSED")
