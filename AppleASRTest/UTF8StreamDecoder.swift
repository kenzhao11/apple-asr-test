import Foundation

struct UTF8StreamDecoder {
    private(set) var text = ""
    private var pending: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> String {
        pending.append(contentsOf: bytes)
        var cursor = 0
        var validEnd = 0
        while cursor < pending.count {
            let first = pending[cursor]
            let length: Int
            if first < 0x80 { length = 1 }
            else if first >= 0xC2 && first <= 0xDF { length = 2 }
            else if first >= 0xE0 && first <= 0xEF { length = 3 }
            else if first >= 0xF0 && first <= 0xF4 { length = 4 }
            else { cursor += 1; validEnd = cursor; continue }
            guard cursor + length <= pending.count else { break }
            let chunk = Array(pending[cursor..<(cursor + length)])
            if String(bytes: chunk, encoding: .utf8) != nil {
                cursor += length
                validEnd = cursor
            } else {
                cursor += 1
                validEnd = cursor
            }
        }
        if validEnd > 0 {
            let prefix = pending.prefix(validEnd)
            if let decoded = String(bytes: prefix, encoding: .utf8) { text += decoded }
            pending.removeFirst(validEnd)
        }
        return text
    }

    mutating func finish() -> String? {
        defer { pending.removeAll() }
        guard pending.isEmpty else { return nil }
        return text
    }
}
