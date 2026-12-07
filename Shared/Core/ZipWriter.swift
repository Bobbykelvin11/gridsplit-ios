import Foundation

/// Minimal zip writer (stored, no compression: JPEG and HEIC do not shrink). Streams to disk.
public final class ZipWriter {
    public enum ZipError: Error { case tooLarge, cannotCreate }

    private struct Entry { let name: [UInt8]; let crc: UInt32; let size: UInt32; let offset: UInt32 }

    private let handle: FileHandle
    private var entries: [Entry] = []
    private var offset: UInt64 = 0
    private let dosTime: UInt16
    private let dosDate: UInt16

    public init(url: URL, date: Date = Date()) throws {
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ZipError.cannotCreate }
        handle = try FileHandle(forWritingTo: url)
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, c.year ?? 1980)
        let hour: Int = c.hour ?? 0, minute: Int = c.minute ?? 0, second: Int = c.second ?? 0
        let month: Int = c.month ?? 1, day: Int = c.day ?? 1
        let t: Int = (hour << 11) | (minute << 5) | (second / 2)
        let d: Int = ((year - 1980) << 9) | (month << 5) | day
        dosTime = UInt16(truncatingIfNeeded: t)
        dosDate = UInt16(truncatingIfNeeded: d)
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for b in raw { crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1) }
        return c
    }

    private func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private func le32(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)] }

    private func write(_ bytes: [UInt8]) throws {
        try handle.write(contentsOf: Data(bytes))
        offset += UInt64(bytes.count)
    }

    public func add(name: String, data: Data) throws {
        guard data.count < Int(UInt32.max), offset < UInt64(UInt32.max) - UInt64(data.count) - 1024 else { throw ZipError.tooLarge }
        let nameBytes = Array(name.utf8)
        let crc = ZipWriter.crc32(data)
        let entry = Entry(name: nameBytes, crc: crc, size: UInt32(data.count), offset: UInt32(offset))
        var header: [UInt8] = []
        header += le32(0x0403_4B50)
        header += le16(20) + le16(0x0800) + le16(0)
        header += le16(dosTime) + le16(dosDate)
        header += le32(crc) + le32(entry.size) + le32(entry.size)
        header += le16(UInt16(nameBytes.count)) + le16(0)
        header += nameBytes
        try write(header)
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
        entries.append(entry)
    }

    public func finish() throws {
        let cdStart = offset
        for e in entries {
            var h: [UInt8] = []
            h += le32(0x0201_4B50)
            h += le16(20) + le16(20) + le16(0x0800) + le16(0)
            h += le16(dosTime) + le16(dosDate)
            h += le32(e.crc) + le32(e.size) + le32(e.size)
            h += le16(UInt16(e.name.count)) + le16(0) + le16(0) + le16(0) + le16(0)
            h += le32(0) + le32(e.offset)
            h += e.name
            try write(h)
        }
        let cdSize = offset - cdStart
        var end: [UInt8] = []
        end += le32(0x0605_4B50) + le16(0) + le16(0)
        end += le16(UInt16(entries.count)) + le16(UInt16(entries.count))
        end += le32(UInt32(cdSize)) + le32(UInt32(cdStart)) + le16(0)
        try write(end)
        try handle.close()
    }
}
