import Foundation

func fail(_ message: String) -> Never { fputs("ASSERTION FAILED: \(message)\n", stderr); exit(1) }
func check(_ condition: Bool, _ message: String) { if !condition { fail(message) } }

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
print("UTF8 PASS: 1-byte, 2-byte, random chunks -> \(mixed)")

func noise(_ count: Int) -> [Float] {
    var value: UInt64 = 0x4f1bbcdc
    return (0..<count).map { _ in value = value &* 2862933555777941757 &+ 3037000493; return Float((Double((value >> 33) & 65535) / 32767.5 - 1) * 0.00316) }
}
var segmenter = SegmenterCore()
_ = segmenter.ingest(noise(24_000), silenceMs: 600)
let sentence = Array(repeating: Float(0.08), count: 16_000)
let pause = Array(repeating: Float(0), count: 8_000)
let finalSilence = Array(repeating: Float(0), count: 32_000)
var outputs = segmenter.ingest(sentence + pause + sentence + finalSilence, silenceMs: 600)
if outputs.isEmpty { outputs += segmenter.finishPending() }
check(outputs.count == 1, "600ms pause should keep sentences together, got \(outputs.count)")
let segment = outputs[0]
check(segment.startTime < 1.5, "segment should begin before speech with preroll, got \(segment.startTime)")
check(segment.endTime > 3.5, "segment end should include silence-start timestamp, got \(segment.endTime)")
print("Segmenter PASS: count=\(outputs.count), start=\(String(format: "%.3f", segment.startTime))s, end=\(String(format: "%.3f", segment.endTime))s; 400ms setting: print-only (not separately asserted)")
print("ALL ASSERTIONS PASSED")
