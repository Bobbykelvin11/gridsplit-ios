import XCTest
@testable import GridSplitCore

final class ZipTests: XCTestCase {
    func testCRC32KnownVector() {
        XCTAssertEqual(ZipWriter.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(ZipWriter.crc32(Data()), 0)
    }

    private func u16(_ d: Data, _ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    private func u32(_ d: Data, _ o: Int) -> Int { u16(d, o) | u16(d, o + 2) << 16 }

    func testArchiveStructureIsReadable() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gridsplit-test-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        let a = Data((0..<1000).map { UInt8($0 % 251) }), b = Data("hello".utf8)
        let z = try ZipWriter(url: url)
        try z.add(name: "GridSplit_001.jpg", data: a)
        try z.add(name: "GridSplit_002.heic", data: b)
        try z.finish()
        let d = try Data(contentsOf: url)
        XCTAssertEqual(u32(d, 0), 0x04034B50)
        let eocd = d.count - 22
        XCTAssertEqual(u32(d, eocd), 0x06054B50)
        XCTAssertEqual(u16(d, eocd + 10), 2)
        let cdOffset = u32(d, eocd + 16)
        XCTAssertEqual(u32(d, cdOffset), 0x02014B50)
        XCTAssertEqual(u32(d, cdOffset + 16), Int(ZipWriter.crc32(a)))
        XCTAssertEqual(u32(d, cdOffset + 24), 1000)
        // second local header lives where the central directory says
        let second = cdOffset + 46 + "GridSplit_001.jpg".utf8.count
        XCTAssertEqual(u32(d, second), 0x02014B50)
        XCTAssertEqual(u32(d, u32(d, second + 42)), 0x04034B50)
    }

    func testSystemUnzipAcceptsTheArchive() throws {
        let unzip = ["/usr/bin/unzip", "/usr/local/bin/unzip", "/opt/homebrew/bin/unzip"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let tool = unzip else { throw XCTSkip("unzip not installed") }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gridsplit-test-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: url) }
        let z = try ZipWriter(url: url)
        for i in 1...5 { try z.add(name: String(format: "GridSplit_%03d.jpg", i), data: Data((0..<5000).map { UInt8(($0 + i) % 256) })) }
        try z.finish()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-t", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe; p.standardError = pipe
        try p.run()
        p.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0, out)
        XCTAssertTrue(out.contains("No errors"), out)
    }
}
