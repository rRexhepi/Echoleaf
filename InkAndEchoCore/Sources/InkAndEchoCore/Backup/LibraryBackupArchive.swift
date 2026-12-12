import Compression
import CryptoKit
import Foundation
import ZIPFoundation

/// One record of a zip's central directory, read from the raw bytes so the
/// safety checks see every entry exactly as the file lists it, duplicates
/// and foreign host attributes included.
struct ZipCentralRecord: Sendable {
    let nameBytes: [UInt8]
    let name: String
    let flags: UInt16
    let method: UInt16
    let crc32: UInt32
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let localHeaderOffset: UInt64
    let externalAttributes: UInt32

    var isSymlink: Bool { (externalAttributes >> 16) & 0xF000 == 0xA000 }
    var isEncrypted: Bool { flags & 1 != 0 }
}

/// The central directory parser. Throws `notValid` for anything it cannot read.
enum ZipCentralDirectory {
    /// The most entries a valid backup can have: 5,000 books of 20 entries,
    /// 1,000 unknown entries, the manifest and the settings.
    static let maximumEntries = LibraryBackup.Limits.books * LibraryBackup.Limits.entriesPerBook
        + LibraryBackup.Limits.unknownEntries + 2
    static let maximumDirectoryBytes: UInt64 = 64 << 20

    static func read(_ url: URL) throws -> [ZipCentralRecord] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw LibraryBackupError.notValid }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= 22 else { throw LibraryBackupError.notValid }
        let tailLength = min(size, 22 + 65_535 + 20)
        let tail = try read(handle, at: size - tailLength, count: Int(tailLength))
        guard let eocd = lastIndex(of: [0x50, 0x4B, 0x05, 0x06], in: tail, from: tail.count - 22) else {
            throw LibraryBackupError.notValid
        }
        var entries = UInt64(le16(tail, eocd + 10))
        var directorySize = UInt64(le32(tail, eocd + 12))
        var directoryOffset = UInt64(le32(tail, eocd + 16))
        if entries == 0xFFFF || directorySize == 0xFFFF_FFFF || directoryOffset == 0xFFFF_FFFF {
            // zip64: the locator sits just before the end record.
            let locator = eocd - 20
            guard locator >= 0, Array(tail[locator..<(locator + 4)]) == [0x50, 0x4B, 0x06, 0x07] else {
                throw LibraryBackupError.notValid
            }
            let recordOffset = le64(tail, locator + 8)
            guard size >= 56, recordOffset <= size - 56 else { throw LibraryBackupError.notValid }
            let record = try read(handle, at: recordOffset, count: 56)
            guard Array(record[0..<4]) == [0x50, 0x4B, 0x06, 0x06] else { throw LibraryBackupError.notValid }
            entries = le64(record, 32)
            directorySize = le64(record, 40)
            directoryOffset = le64(record, 48)
        }
        guard entries <= UInt64(maximumEntries), directorySize <= maximumDirectoryBytes,
              directoryOffset <= size, directorySize <= size - directoryOffset else {
            throw LibraryBackupError.notValid
        }
        let directory = try read(handle, at: directoryOffset, count: Int(directorySize))
        var records: [ZipCentralRecord] = []
        records.reserveCapacity(Int(entries))
        var cursor = 0
        for _ in 0..<entries {
            guard cursor + 46 <= directory.count,
                  Array(directory[cursor..<(cursor + 4)]) == [0x50, 0x4B, 0x01, 0x02] else {
                throw LibraryBackupError.notValid
            }
            let flags = le16(directory, cursor + 8)
            let method = le16(directory, cursor + 10)
            let crc = le32(directory, cursor + 16)
            var compressed = UInt64(le32(directory, cursor + 20))
            var uncompressed = UInt64(le32(directory, cursor + 24))
            let nameLength = Int(le16(directory, cursor + 28))
            let extraLength = Int(le16(directory, cursor + 30))
            let commentLength = Int(le16(directory, cursor + 32))
            let external = le32(directory, cursor + 38)
            var offset = UInt64(le32(directory, cursor + 42))
            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let end = extraStart + extraLength + commentLength
            guard end <= directory.count else { throw LibraryBackupError.notValid }
            let nameBytes = Array(directory[nameStart..<extraStart])
            // zip64 extended information holds the values set to all ones.
            var extra = extraStart
            while extra + 4 <= extraStart + extraLength {
                let id = le16(directory, extra)
                let length = Int(le16(directory, extra + 2))
                let body = extra + 4
                guard body + length <= extraStart + extraLength else { throw LibraryBackupError.notValid }
                if id == 0x0001 {
                    var field = body
                    func next() throws -> UInt64 {
                        guard field + 8 <= body + length else { throw LibraryBackupError.notValid }
                        defer { field += 8 }
                        return le64(directory, field)
                    }
                    if uncompressed == 0xFFFF_FFFF { uncompressed = try next() }
                    if compressed == 0xFFFF_FFFF { compressed = try next() }
                    if offset == 0xFFFF_FFFF { offset = try next() }
                }
                extra = body + length
            }
            let usesUTF8 = flags & (1 << 11) != 0
            let name = (usesUTF8 ? String(bytes: nameBytes, encoding: .utf8) : nil)
                ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
            records.append(ZipCentralRecord(
                nameBytes: nameBytes, name: name, flags: flags, method: method, crc32: crc,
                compressedSize: compressed, uncompressedSize: uncompressed, localHeaderOffset: offset,
                externalAttributes: external
            ))
            cursor = end
        }
        return records
    }

    /// Section 9's name rules. Any failure refuses the whole archive.
    static func validate(_ records: [ZipCentralRecord]) throws {
        var seen = Set<[UInt8]>()
        for record in records {
            let bytes = record.nameBytes
            guard !bytes.isEmpty, !record.isSymlink,
                  !bytes.contains(where: { $0 < 0x20 || $0 == 0x7F || $0 == 0x5C }),
                  bytes[0] != 0x2F else { throw LibraryBackupError.notValid }
            // A drive letter, as in C: or C:\.
            if bytes.count >= 2, bytes[1] == 0x3A,
               (65...90).contains(bytes[0]) || (97...122).contains(bytes[0]) { throw LibraryBackupError.notValid }
            if bytes.split(separator: 0x2F, omittingEmptySubsequences: false).contains(where: { $0.elementsEqual([0x2E, 0x2E]) }) {
                throw LibraryBackupError.notValid
            }
            let folded = bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }
            guard seen.insert(folded).inserted else { throw LibraryBackupError.notValid }
        }
    }

    private static func read(_ handle: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8] {
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw LibraryBackupError.notValid
            }
            return Array(data)
        } catch {
            throw LibraryBackupError.notValid
        }
    }

    private static func lastIndex(of signature: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard start >= 0 else { return nil }
        for index in stride(from: start, through: 0, by: -1)
        where bytes[index] == signature[0] && Array(bytes[index..<(index + 4)]) == signature {
            return index
        }
        return nil
    }

    private static func le16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
        UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
    }

    private static func le32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) }
    }

    private static func le64(_ bytes: [UInt8], _ at: Int) -> UInt64 {
        (0..<8).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * $1) }
    }
}

/// Why one entry could not be read. The caller decides whether that costs
/// a book or the whole file.
enum LibraryBackupEntryError: Error, Equatable {
    case missing
    case tooLarge
    case damaged
}

/// A backup opened for reading. Every name has passed section 9's rules,
/// and every read is bounded, size-checked and CRC-checked as it streams.
/// Reading uses the central directory's own offsets and sizes (zip64
/// included) rather than trusting local headers.
final class LibraryBackupArchiveReader {
    let records: [String: ZipCentralRecord]
    private let handle: FileHandle
    private let fileSize: UInt64
    private static let chunk = 64 << 10

    init(url: URL) throws {
        let list = try ZipCentralDirectory.read(url)
        try ZipCentralDirectory.validate(list)
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd() else {
            throw LibraryBackupError.notValid
        }
        self.handle = handle
        fileSize = size
        records = Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        try checkLayout(list)
    }

    /// No two entries share bytes: each local header and its data lie apart
    /// (section 9, against crafted overlapping entries).
    private func checkLayout(_ list: [ZipCentralRecord]) throws {
        var ranges: [(start: UInt64, end: UInt64)] = []
        ranges.reserveCapacity(list.count)
        for record in list {
            guard let start = try? dataStart(of: record) else { throw LibraryBackupError.notValid }
            ranges.append((record.localHeaderOffset, start + record.compressedSize))
        }
        ranges.sort { $0.start < $1.start }
        for (previous, next) in zip(ranges, ranges.dropFirst()) where next.start < previous.end {
            throw LibraryBackupError.notValid
        }
    }

    deinit { try? handle.close() }

    func contains(_ name: String) -> Bool { records[name] != nil }

    func data(_ name: String, limit: Int64) throws -> Data {
        var data = Data()
        _ = try stream(name, limit: limit) { data.append($0) }
        return data
    }

    /// Streams an entry to a new file, returning its SHA-256. The file is
    /// removed if anything fails.
    func extract(_ name: String, limit: Int64, to destination: URL, progress: (Int64) -> Void = { _ in }) throws -> String {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let output = try? FileHandle(forWritingTo: destination) else { throw LibraryBackupEntryError.damaged }
        var completed = false
        defer {
            try? output.close()
            if !completed { try? FileManager.default.removeItem(at: destination) }
        }
        var hasher = SHA256()
        try stream(name, limit: limit) { chunk in
            hasher.update(data: chunk)
            try output.write(contentsOf: chunk)
            progress(Int64(chunk.count))
        }
        try output.synchronize()
        completed = true
        return sha256Hex(hasher.finalize())
    }

    /// The bytes of one entry in bounded chunks. Fails on a size above the
    /// limit or the declared size, a short entry, or a CRC mismatch.
    @discardableResult
    func stream(_ name: String, limit: Int64, consumer: (Data) throws -> Void) throws -> Int64 {
        guard let record = records[name] else { throw LibraryBackupEntryError.missing }
        guard !record.isEncrypted, record.method == 0 || record.method == 8 else { throw LibraryBackupEntryError.damaged }
        guard record.uncompressedSize <= UInt64(limit) else { throw LibraryBackupEntryError.tooLarge }
        let declared = Int64(record.uncompressedSize)
        var total: Int64 = 0
        var crc = CRC32(0)
        let emit: (Data) throws -> Void = { chunk in
            if Task.isCancelled { throw CancellationError() }
            total += Int64(chunk.count)
            guard total <= declared else { throw LibraryBackupEntryError.damaged }
            crc = chunk.crc32(checksum: crc)
            do {
                try consumer(chunk)
            } catch {
                throw ConsumerFailure(error: error)
            }
        }
        do {
            let start = try dataStart(of: record)
            if record.method == 0 {
                guard record.compressedSize == record.uncompressedSize else { throw LibraryBackupEntryError.damaged }
                try readRaw(from: start, count: record.compressedSize, into: emit)
            } else {
                try inflate(from: start, count: record.compressedSize, into: emit)
            }
        } catch let failure as ConsumerFailure {
            // The receiver's own error, a full disk for one, is not damage.
            throw failure.error
        } catch let error as CancellationError {
            throw error
        } catch let error as LibraryBackupEntryError {
            throw error
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw LibraryBackupEntryError.damaged
        }
        guard total == declared, crc == record.crc32 else { throw LibraryBackupEntryError.damaged }
        return total
    }

    private struct ConsumerFailure: Error {
        let error: any Error
    }

    private func read(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else { throw LibraryBackupEntryError.damaged }
        return data
    }

    private func dataStart(of record: ZipCentralRecord) throws -> UInt64 {
        guard record.localHeaderOffset <= fileSize, fileSize - record.localHeaderOffset >= 30 else {
            throw LibraryBackupEntryError.damaged
        }
        let header = [UInt8](try read(at: record.localHeaderOffset, count: 30))
        guard header[0..<4].elementsEqual([0x50, 0x4B, 0x03, 0x04]) else { throw LibraryBackupEntryError.damaged }
        let nameLength = UInt64(header[26]) | UInt64(header[27]) << 8
        let extraLength = UInt64(header[28]) | UInt64(header[29]) << 8
        let start = record.localHeaderOffset + 30 + nameLength + extraLength
        guard start <= fileSize, record.compressedSize <= fileSize - start else { throw LibraryBackupEntryError.damaged }
        return start
    }

    private func readRaw(from start: UInt64, count: UInt64, into emit: (Data) throws -> Void) throws {
        var offset: UInt64 = 0
        try handle.seek(toOffset: start)
        while offset < count {
            let size = Int(min(UInt64(Self.chunk), count - offset))
            guard let data = try handle.read(upToCount: size), data.count == size else { throw LibraryBackupEntryError.damaged }
            try emit(data)
            offset += UInt64(size)
        }
    }

    /// Raw DEFLATE (RFC 1951), streamed through the Compression framework.
    private func inflate(from start: UInt64, count: UInt64, into emit: (Data) throws -> Void) throws {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw LibraryBackupEntryError.damaged
        }
        defer { compression_stream_destroy(stream) }
        let input = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.chunk)
        defer {
            input.deallocate()
            output.deallocate()
        }
        stream.pointee.src_size = 0
        stream.pointee.dst_ptr = output
        stream.pointee.dst_size = Self.chunk
        var consumed: UInt64 = 0
        try handle.seek(toOffset: start)
        while true {
            if stream.pointee.src_size == 0, consumed < count {
                let size = Int(min(UInt64(Self.chunk), count - consumed))
                guard let data = try handle.read(upToCount: size), data.count == size else { throw LibraryBackupEntryError.damaged }
                data.copyBytes(to: input, count: size)
                stream.pointee.src_ptr = UnsafePointer(input)
                stream.pointee.src_size = size
                consumed += UInt64(size)
            }
            let finishing = consumed == count
            let status = compression_stream_process(stream, finishing ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
            guard status != COMPRESSION_STATUS_ERROR else { throw LibraryBackupEntryError.damaged }
            let produced = Self.chunk - stream.pointee.dst_size
            if produced > 0 {
                try emit(Data(bytes: output, count: produced))
                stream.pointee.dst_ptr = output
                stream.pointee.dst_size = Self.chunk
            }
            if status == COMPRESSION_STATUS_END { return }
            // All input given and nothing more comes out: a truncated stream.
            if finishing, stream.pointee.src_size == 0, produced == 0 { throw LibraryBackupEntryError.damaged }
        }
    }
}

/// Builds a backup file in a staging location, one entry at a time.
final class LibraryBackupArchiveWriter {
    let url: URL
    private let archive: Archive

    init(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        do {
            archive = try Archive(url: url, accessMode: .create)
        } catch {
            throw LibraryBackupError.destinationUnavailable
        }
        self.url = url
    }

    /// A JSON or small entry, compressed.
    func add(_ name: String, data: Data, compress: Bool = true) throws {
        try Task.checkCancellation()
        try archive.addEntry(
            with: name, type: .file, uncompressedSize: Int64(data.count),
            compressionMethod: compress ? .deflate : .none
        ) { position, size in
            let start = Int(position)
            return data.subdata(in: start..<min(data.count, start + size))
        }
    }

    /// A media file, stored and hashed as it streams. Returns its size and
    /// SHA-256.
    func addFile(_ name: String, from source: URL, progress: (Int64) -> Void = { _ in }) throws -> (bytes: Int64, sha256: String) {
        try Task.checkCancellation()
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var hasher = SHA256()
        var next: Int64 = 0
        try archive.addEntry(
            with: name, type: .file, uncompressedSize: size, compressionMethod: .none,
            bufferSize: 1 << 20
        ) { position, chunkSize in
            if Task.isCancelled { throw CancellationError() }
            guard position == next else { throw LibraryBackupEntryError.damaged }
            try handle.seek(toOffset: UInt64(position))
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            // The file changing size under the writer is a failed backup.
            guard chunk.count == min(chunkSize, Int(size - position)) else { throw LibraryBackupEntryError.damaged }
            hasher.update(data: chunk)
            next += Int64(chunk.count)
            progress(Int64(chunk.count))
            return chunk
        }
        guard next == size else { throw LibraryBackupEntryError.damaged }
        return (size, sha256Hex(hasher.finalize()))
    }
}
