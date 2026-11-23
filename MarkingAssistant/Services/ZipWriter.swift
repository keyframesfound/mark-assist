import Foundation

/// Minimal store-only ZIP writer (no compression — PDFs are already
/// compressed). Produces standard archives readable everywhere.
enum ZipWriter {
    struct Entry {
        let name: String
        let data: Data
    }

    /// Build the archive from files already on disk, one at a time.
    ///
    /// `archive(entries:)` held every PDF in memory and then built a second
    /// copy of the whole archive — a class of thirty papers was hundreds of
    /// megabytes, and the zip export died under it. This reads a file, writes
    /// it out, and lets it go.
    static func write(files: [(name: String, url: URL)], to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var central = Data()
        var offset: UInt32 = 0

        for file in files {
            let data = try Data(contentsOf: file.url)
            let crc = crc32(data)
            let nameData = Data(safeName(file.name).utf8)

            var header = Data()
            header.appendLE(UInt32(0x04034B50))
            header.appendLE(UInt16(20))
            header.appendLE(UInt16(0))
            header.appendLE(UInt16(0))
            header.appendLE(UInt16(0))
            header.appendLE(UInt16(0x21))
            header.appendLE(crc)
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt32(data.count))
            header.appendLE(UInt16(nameData.count))
            header.appendLE(UInt16(0))
            header.append(nameData)

            try handle.write(contentsOf: header)
            try handle.write(contentsOf: data)

            var record = Data()
            record.appendLE(UInt32(0x02014B50))
            record.appendLE(UInt16(20))
            record.appendLE(UInt16(20))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0x21))
            record.appendLE(crc)
            record.appendLE(UInt32(data.count))
            record.appendLE(UInt32(data.count))
            record.appendLE(UInt16(nameData.count))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0))
            record.appendLE(UInt16(0))
            record.appendLE(UInt32(0))
            record.appendLE(offset)
            record.append(nameData)
            central.append(record)

            offset += UInt32(header.count + data.count)
        }

        let centralOffset = offset
        try handle.write(contentsOf: central)

        var end = Data()
        end.appendLE(UInt32(0x06054B50))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(0))
        end.appendLE(UInt16(UInt16(files.count)))
        end.appendLE(UInt16(UInt16(files.count)))
        end.appendLE(UInt32(central.count))
        end.appendLE(UInt32(centralOffset))
        end.appendLE(UInt16(0))
        try handle.write(contentsOf: end)
    }

    /// A student called "Chan / Tai" must not turn into a subdirectory.
    private static func safeName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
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
