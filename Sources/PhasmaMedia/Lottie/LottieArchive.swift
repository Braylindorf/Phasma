import Compression
import Foundation
import PhasmaCore

/// Reads the central directory so entries using ZIP data descriptors work as well.
/// ZIP APPNOTE §4.3, https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT
struct LottieArchive {
    private struct Entry {
        let flags: Int
        let method: Int
        let checksum: UInt32
        let compressed: Int
        let expanded: Int
        let offset: Int
    }

    private let data: Data
    private let entries: [String: Entry]

    init(_ data: Data) throws {
        self.data = data
        guard data.count >= 22 else { throw Self.invalid }
        let minimum = max(0, data.count - 65_557)
        guard let end = stride(from: data.count - 22, through: minimum, by: -1).first(where: {
            data.zip32($0) == 0x06054b50 && $0 + 22 + data.zip16($0 + 20) == data.count
        }), data.zip16(end + 4) == 0, data.zip16(end + 6) == 0,
            data.zip16(end + 8) == data.zip16(end + 10) else { throw Self.invalid }
        var offset = Int(data.zip32(end + 16))
        let limit = offset + Int(data.zip32(end + 12))
        guard limit <= end else { throw Self.invalid }
        var entries: [String: Entry] = [:]
        for _ in 0..<data.zip16(end + 10) {
            guard offset + 46 <= limit, data.zip32(offset) == 0x02014b50 else { throw Self.invalid }
            let nameStart = offset + 46, nameEnd = nameStart + data.zip16(offset + 28)
            let next = nameEnd + data.zip16(offset + 30) + data.zip16(offset + 32)
            guard next <= limit, data.zip16(offset + 34) == 0 else { throw Self.invalid }
            if let name = String(data: data[nameStart..<nameEnd], encoding: .utf8), entries[name] == nil {
                entries[name] = Entry(flags: data.zip16(offset + 8), method: data.zip16(offset + 10),
                                      checksum: data.zip32(offset + 16), compressed: Int(data.zip32(offset + 20)),
                                      expanded: Int(data.zip32(offset + 24)), offset: Int(data.zip32(offset + 42)))
            }
            offset = next
        }
        self.entries = entries
    }

    func read(_ name: String, maximumSize: Int) throws -> Data? {
        guard let entry = entries[name] else { return nil }
        let offset = entry.offset
        guard entry.flags & 1 == 0, entry.expanded <= maximumSize, offset + 30 <= data.count,
              data.zip32(offset) == 0x04034b50, data.zip16(offset + 8) == entry.method,
              data.zip16(offset + 6) & 1 == 0 else { throw Self.invalid }
        let start = offset + 30 + data.zip16(offset + 26) + data.zip16(offset + 28)
        guard start + entry.compressed <= data.count else { throw Self.invalid }
        let result: Data
        switch entry.method {
        case 0:
            guard entry.compressed == entry.expanded else { throw Self.invalid }
            result = data.subdata(in: start..<(start + entry.compressed))
        case 8:
            var expanded = Data(count: entry.expanded + 1)
            let capacity = expanded.count
            let count = expanded.withUnsafeMutableBytes { output in
                data.withUnsafeBytes { input -> Int in
                    guard let destination = output.bindMemory(to: UInt8.self).baseAddress,
                          let source = input.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                    return compression_decode_buffer(destination, capacity, source + start, entry.compressed,
                                                     nil, COMPRESSION_ZLIB)
                }
            }
            guard count == entry.expanded else { throw Self.invalid }
            expanded.count = count
            result = expanded
        default: throw Self.invalid
        }
        guard Self.crc32(result) == entry.checksum else { throw Self.invalid }
        return result
    }

    private static let invalid = PhasmaError("The dotLottie archive is damaged or uses an unsupported ZIP format.")

    private static let crcTable = (UInt32(0)...255).map { byte in
        (0..<8).reduce(byte) { checksum, _ in
            (checksum >> 1) ^ (checksum & 1 == 0 ? 0 : 0xedb88320)
        }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { (crc, byte) in
            (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 255)]
        }
    }
}

private extension Data {
    func zip16(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }
    func zip32(_ offset: Int) -> UInt32 {
        UInt32(zip16(offset)) | UInt32(zip16(offset + 2)) << 16
    }
}
