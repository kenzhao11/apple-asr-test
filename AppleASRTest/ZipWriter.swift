import Foundation

struct ZipWriter {
    static func write(files: [(name: String, data: Data)], to url: URL) throws {
        var output = Data()
        var central = Data()
        func u16(_ value: UInt16, into data: inout Data) { data.append(UInt8(value & 0xff)); data.append(UInt8(value >> 8)) }
        func u32(_ value: UInt32, into data: inout Data) { u16(UInt16(value & 0xffff), into: &data); u16(UInt16(value >> 16), into: &data) }
        for file in files {
            let name = Data(file.name.utf8)
            let crc = crc32(file.data)
            let offset = UInt32(output.count)
            u32(0x04034b50, into: &output); u16(20, into: &output); u16(0x0800, into: &output); u16(0, into: &output)
            u16(0, into: &output); u16(0, into: &output); u32(crc, into: &output)
            u32(UInt32(file.data.count), into: &output); u32(UInt32(file.data.count), into: &output)
            u16(UInt16(name.count), into: &output); u16(0, into: &output); output.append(name); output.append(file.data)
            u32(0x02014b50, into: &central); u16(20, into: &central); u16(20, into: &central); u16(0x0800, into: &central); u16(0, into: &central)
            u16(0, into: &central); u16(0, into: &central); u32(crc, into: &central)
            u32(UInt32(file.data.count), into: &central); u32(UInt32(file.data.count), into: &central)
            u16(UInt16(name.count), into: &central); u16(0, into: &central); u16(0, into: &central)
            u16(0, into: &central); u16(0, into: &central); u32(0, into: &central); u32(offset, into: &central); central.append(name)
        }
        let centralOffset = UInt32(output.count); output.append(central)
        u32(0x06054b50, into: &output); u16(0, into: &output); u16(0, into: &output)
        u16(UInt16(files.count), into: &output); u16(UInt16(files.count), into: &output)
        u32(UInt32(central.count), into: &output); u32(centralOffset, into: &output); u16(0, into: &output)
        try output.write(to: url, options: .atomic)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) }
        }
        return ~crc
    }
}
