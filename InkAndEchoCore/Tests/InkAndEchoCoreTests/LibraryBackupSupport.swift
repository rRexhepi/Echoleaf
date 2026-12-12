import AVFoundation
import Foundation
import Testing
@testable import InkAndEchoCore

/// The shared fixtures in Resources/library-backup, read as the Dart half reads them.
enum LibraryBackupFixtures {
    static func url(_ name: String) throws -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        return try #require(Bundle.module.url(forResource: base, withExtension: ext, subdirectory: "Resources/library-backup"))
    }

    static func json(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url(name))) as? [String: Any])
    }

    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("library-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func silentWAV(at url: URL, seconds: Double = 1) throws {
        let sampleRate = 8000.0
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try #require(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(frames))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    static func fileCount(in directory: URL) -> Int {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        var count = 0
        while enumerator?.nextObject() != nil { count += 1 }
        return count
    }
}

/// Hand-built zip files for the safety cases a generator cannot write:
/// NUL in a name, a foreign host's symlink, zip64 records.
enum ZipBytes {
    struct Item {
        var name: [UInt8]
        var data: Data
        var versionMadeBy: UInt16 = 0x0314
        var externalAttributes: UInt32 = 0o100644 << 16
        var declaredSize: UInt32?
        /// The uncompressed size the headers state, the stored bytes unchanged.
        var statedUncompressed: UInt32?
        var method: UInt16 = 0
        /// Point the central directory at an earlier item's local header.
        var sharesHeaderOf: Int?
    }

    static func make(_ items: [Item], zip64: Bool = false) -> Data {
        var out = Data()
        var central = Data()
        var offsets: [UInt32] = []
        for item in items {
            offsets.append(UInt32(out.count))
            let offset = item.sharesHeaderOf.map { offsets[$0] } ?? UInt32(out.count)
            let crc = crc32(item.data)
            let size = item.declaredSize ?? UInt32(item.data.count)
            let usize = item.statedUncompressed ?? size
            out.append(le32(0x0403_4B50)); out.append(le16(20)); out.append(le16(1 << 11)); out.append(le16(item.method))
            out.append(le16(0)); out.append(le16(0x5B8C)); out.append(le32(crc))
            out.append(le32(size)); out.append(le32(usize))
            out.append(le16(UInt16(item.name.count))); out.append(le16(0))
            out.append(contentsOf: item.name); out.append(item.data)

            var extra = Data()
            if zip64 {
                extra.append(le16(0x0001)); extra.append(le16(24))
                extra.append(le64(UInt64(usize))); extra.append(le64(UInt64(size))); extra.append(le64(UInt64(offset)))
            }
            central.append(le32(0x0201_4B50)); central.append(le16(item.versionMadeBy)); central.append(le16(zip64 ? 45 : 20))
            central.append(le16(1 << 11)); central.append(le16(item.method)); central.append(le16(0)); central.append(le16(0x5B8C))
            central.append(le32(crc))
            central.append(le32(zip64 ? 0xFFFF_FFFF : size)); central.append(le32(zip64 ? 0xFFFF_FFFF : usize))
            central.append(le16(UInt16(item.name.count))); central.append(le16(UInt16(extra.count))); central.append(le16(0))
            central.append(le16(0)); central.append(le16(0)); central.append(le32(item.externalAttributes))
            central.append(le32(zip64 ? 0xFFFF_FFFF : offset))
            central.append(contentsOf: item.name); central.append(extra)
        }
        let directoryOffset = out.count
        out.append(central)
        if zip64 {
            let recordOffset = out.count
            out.append(le32(0x0606_4B50)); out.append(le64(44)); out.append(le16(45)); out.append(le16(45))
            out.append(le32(0)); out.append(le32(0)); out.append(le64(UInt64(items.count))); out.append(le64(UInt64(items.count)))
            out.append(le64(UInt64(central.count))); out.append(le64(UInt64(directoryOffset)))
            out.append(le32(0x0706_4B50)); out.append(le32(0)); out.append(le64(UInt64(recordOffset))); out.append(le32(1))
            out.append(le32(0x0605_4B50)); out.append(le16(0)); out.append(le16(0))
            out.append(le16(0xFFFF)); out.append(le16(0xFFFF)); out.append(le32(0xFFFF_FFFF)); out.append(le32(0xFFFF_FFFF))
            out.append(le16(0))
        } else {
            out.append(le32(0x0605_4B50)); out.append(le16(0)); out.append(le16(0))
            out.append(le16(UInt16(items.count))); out.append(le16(UInt16(items.count)))
            out.append(le32(UInt32(central.count))); out.append(le32(UInt32(directoryOffset))); out.append(le16(0))
        }
        return out
    }

    static func manifest(books: String = "[]") -> Data {
        Data("""
        {"format":"echoleaf-library-backup","formatVersion":1,"createdAt":"2026-12-12T10:00:00.000Z",
         "app":{"platform":"ios","version":"1"},"contents":"data","settingsIncluded":false,"books":\(books)}
        """.utf8)
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le64(_ value: UInt64) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
}

/// A small deterministic generator for the damaged-input fuzz.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

extension Data {
    /// A hand-built manifest with a `sizes` object of this value.
    func replacingSize(_ value: Int64) -> Data {
        var text = String(decoding: self, as: UTF8.self)
        text = text.replacingOccurrences(of: "\"books\":", with: "\"sizes\":{\"dataBytes\":\(value),\"filesBytes\":\(value)},\"books\":")
        return Data(text.utf8)
    }
}

extension ZipBytes {
    static let hashA = String(repeating: "a", count: 64)

    static func book(_ key: String, extra: String = "") -> String {
        #"{"key":"\#(key)","title":"Book \#(key)","author":"A","fingerprint":{"wordListSha256":"\#(hashA)"},"ebook":{"extension":"epub"}\#(extra)}"#
    }

    static func manifest(books: [String], contents: String = "data") -> Data {
        Data("""
        {"format":"echoleaf-library-backup","formatVersion":1,"createdAt":"2026-12-12T10:00:00.000Z",
         "app":{"platform":"ios","version":"1"},"contents":"\(contents)","settingsIncluded":false,"books":[\(books.joined(separator: ","))]}
        """.utf8)
    }

    static func item(_ name: String, _ text: String = "{}", stated: UInt32? = nil, method: UInt16 = 0) -> Item {
        Item(name: Array(name.utf8), data: Data(text.utf8), statedUncompressed: stated, method: method)
    }
}
