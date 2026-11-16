import Foundation

/// Minimal store-only ZIP writer (no compression — PDFs are already
/// compressed). Produces standard archives readable everywhere.
enum ZipWriter {
    struct Entry {
        let name: String
        let data: Data
    }

    static func archive(entries: [Entry]) -> Data {
        var output = Data()
        var centralDirectory = Data()

        for entry in entries {
            let crc = crc32(entry.data)
            let nameData = Data(entry.name.utf8)
            let offset = UInt32(output.count)

            // Local file header.
            output.appendLE(UInt32(0x04034B50))       // signature
            output.appendLE(UInt16(20))                // version needed
            output.appendLE(UInt16(0))                 // flags
            output.appendLE(UInt16(0))                 // method: store
            output.appendLE(UInt16(0))                 // mod time
            output.appendLE(UInt16(0x21))              // mod date (1980-01-01)
            output.appendLE(crc)
            output.appendLE(UInt32(entry.data.count))  // compressed size
            output.appendLE(UInt32(entry.data.count))  // uncompressed size
            output.appendLE(UInt16(nameData.count))
            output.appendLE(UInt16(0))                 // extra length
            output.append(nameData)
            output.append(entry.data)

            // Central directory record.
            centralDirectory.appendLE(UInt32(0x02014B50))
            centralDirectory.appendLE(UInt16(20))      // version made by
            centralDirectory.appendLE(UInt16(20))      // version needed
            centralDirectory.appendLE(UInt16(0))       // flags
            centralDirectory.appendLE(UInt16(0))       // method: store
            centralDirectory.appendLE(UInt16(0))       // mod time
            centralDirectory.appendLE(UInt16(0x21))    // mod date
            centralDirectory.appendLE(crc)
            centralDirectory.appendLE(UInt32(entry.data.count))
            centralDirectory.appendLE(UInt32(entry.data.count))
            centralDirectory.appendLE(UInt16(nameData.count))
            centralDirectory.appendLE(UInt16(0))       // extra
            centralDirectory.appendLE(UInt16(0))       // comment
            centralDirectory.appendLE(UInt16(0))       // disk number
            centralDirectory.appendLE(UInt16(0))       // internal attrs
            centralDirectory.appendLE(UInt32(0))       // external attrs
            centralDirectory.appendLE(offset)
            centralDirectory.append(nameData)
        }

        let centralOffset = UInt32(output.count)
        output.append(centralDirectory)

        // End of central directory.
        output.appendLE(UInt32(0x06054B50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt16(entries.count))
        output.appendLE(UInt32(centralDirectory.count))
        output.appendLE(centralOffset)
        output.appendLE(UInt16(0))

        return output
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = (0..<256).map { index -> UInt32 in
            var c = UInt32(index)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            return c
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
