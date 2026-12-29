import Foundation
import Testing
@testable import TagKit

@Suite struct MP4TagsTests {
    // MARK: Fixture builders

    private static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be64(_ v: Int) -> [UInt8] { be32(v >> 32) + be32(v & 0xFFFF_FFFF) }
    /// Four-character codes are Latin-1 (`©nam` is A9 6E 61 6D), not UTF-8.
    private static func fourCC(_ s: String) -> [UInt8] { s.unicodeScalars.map { UInt8($0.value) } }
    private static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] { be32(8 + payload.count) + fourCC(type) + payload }

    private static func textItem(_ type: String, _ text: String) -> [UInt8] {
        box(type, box("data", [0, 0, 0, 1, 0, 0, 0, 0] + Array(text.utf8)))
    }

    private static let audio: [UInt8] = (0..<240).map { UInt8($0 % 251) }

    /// ftyp + moov(mvhd, trak→stco/co64 pointing at the mdat payload, optional udta) + mdat, in either order.
    private static func file(moovFirst: Bool, co64: Bool = false, items: [UInt8]? = nil, hasUdta: Bool = true) -> [UInt8] {
        func moov(offset: Int) -> [UInt8] {
            let table = box(co64 ? "co64" : "stco", [0, 0, 0, 0] + be32(1) + (co64 ? be64(offset) : be32(offset)))
            var children = box("mvhd", [UInt8](repeating: 0, count: 100))
                + box("trak", box("mdia", box("minf", box("stbl", table))))
            if hasUdta, let items {
                children += box("udta", box("meta", [0, 0, 0, 0] + box("hdlr", [UInt8](repeating: 0, count: 24)) + box("ilst", items)))
            }
            return box("moov", children)
        }
        let ftyp = box("ftyp", fourCC("M4A ") + [0, 0, 0, 0] + fourCC("M4A mp42isom"))
        let mdat = box("mdat", audio)
        if moovFirst {
            let size = moov(offset: 0).count
            return ftyp + moov(offset: ftyp.count + size + 8) + mdat
        }
        return ftyp + mdat + moov(offset: ftyp.count + 8)
    }

    private static func write(_ bytes: [UInt8]) throws -> URL {
        let url = Fixtures.tempURL("m4a")
        try Data(bytes).write(to: url)
        return url
    }

    /// The first chunk offset recorded in the file, read back by scanning for the table.
    private static func firstChunkOffset(in bytes: [UInt8]) -> Int? {
        for type in ["stco", "co64"] {
            let code = fourCC(type)
            guard let at = bytes.indices.dropLast(code.count).first(where: { Array(bytes[$0..<($0 + 4)]) == code }) else { continue }
            let entry = at + 4 + 8
            if type == "stco" { return bytes[entry..<(entry + 4)].reduce(0) { $0 << 8 | Int($1) } }
            return bytes[entry..<(entry + 8)].reduce(0) { $0 << 8 | Int($1) }
        }
        return nil
    }

    private static func audioIsReachable(in bytes: [UInt8]) -> Bool {
        guard let offset = firstChunkOffset(in: bytes), offset + audio.count <= bytes.count else { return false }
        return Array(bytes[offset..<(offset + audio.count)]) == audio
    }

    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])

    // MARK: Reading

    @Test func readsTitleAndArtist() throws {
        let items = Self.textItem("©nam", "Dreams") + Self.textItem("©ART", "Kettama")
        let url = try Self.write(Self.file(moovFirst: true, items: items))
        let tags = try MP4Tags.read(url)
        #expect(tags.title == "Dreams")
        #expect(tags.artist == "Kettama")
        #expect(tags.album == nil)
    }

    @Test func fileWithoutIlstReadsAsEmpty() throws {
        let url = try Self.write(Self.file(moovFirst: true))
        #expect(try MP4Tags.read(url) == TrackTags())
    }

    // MARK: Writing — audio integrity

    @Test(arguments: [true, false])
    func writeRoundTripsAndKeepsAudioReachable(moovFirst: Bool) throws {
        let url = try Self.write(Self.file(moovFirst: moovFirst))
        try MP4Tags.write(TrackTags(title: "Comes and Goes", artist: "Kettama"), to: url)
        let tags = try MP4Tags.read(url)
        #expect(tags.title == "Comes and Goes")
        #expect(tags.artist == "Kettama")
        #expect(Self.audioIsReachable(in: try Fixtures.bytes(url)))
    }

    @Test func co64OffsetsAreShiftedWhenMoovPrecedesMdat() throws {
        let url = try Self.write(Self.file(moovFirst: true, co64: true))
        try MP4Tags.write(TrackTags(title: String(repeating: "T", count: 300), artist: "A"), to: url)
        #expect(Self.audioIsReachable(in: try Fixtures.bytes(url)))
    }

    @Test func offsetsStayPutWhenMoovFollowsMdat() throws {
        let before = Self.file(moovFirst: false)
        let url = try Self.write(before)
        try MP4Tags.write(TrackTags(title: "Anything at all"), to: url)
        #expect(Self.firstChunkOffset(in: try Fixtures.bytes(url)) == Self.firstChunkOffset(in: before))
    }

    @Test func shrinkingTheTagsShiftsOffsetsBackDown() throws {
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(TrackTags(title: String(repeating: "L", count: 500)), to: url)
        try MP4Tags.write(TrackTags(title: "s"), to: url)
        #expect(Self.audioIsReachable(in: try Fixtures.bytes(url)))
        #expect(try MP4Tags.read(url).title == "s")
    }

    // MARK: Writing — fields

    @Test func allFieldsRoundTrip() throws {
        let sample = TrackTags(
            title: "Dreams (Extended Mix)", artist: "Bicep", album: "Isles", albumArtist: "Bicep", genre: "Techno",
            comment: "warm-up", label: "CircoLoco Records", key: "8A", isrc: "GBAAA2600001", composer: "Matt McBriar",
            remixer: "Someone", year: "2026-06-12", bpm: 124, trackNumber: 3, discNumber: 2,
            artwork: .init(data: Self.jpeg, mimeType: "image/jpeg"))
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(sample, to: url)
        #expect(try MP4Tags.read(url) == sample)
    }

    @Test func fractionalBPMSurvives() throws {
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(TrackTags(bpm: 123.5), to: url)
        #expect(try MP4Tags.read(url).bpm == 123.5)
    }

    @Test(arguments: [("image/jpeg", jpeg), ("image/png", png)])
    func artworkRoundTripsWithItsMimeType(mime: String, data: Data) throws {
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(TrackTags(title: "T", artwork: .init(data: data, mimeType: mime)), to: url)
        #expect(try MP4Tags.read(url).artwork == .init(data: data, mimeType: mime))
    }

    @Test func unicodeSurvives() throws {
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(TrackTags(title: "Sueño — 夜の海", artist: "Beyoncé"), to: url)
        let tags = try MP4Tags.read(url)
        #expect(tags.title == "Sueño — 夜の海")
        #expect(tags.artist == "Beyoncé")
    }

    @Test func nilFieldsAreRemoved() throws {
        let url = try Self.write(Self.file(moovFirst: true))
        try MP4Tags.write(TrackTags(title: "T", artist: "A", album: "B", artwork: .init(data: Self.jpeg, mimeType: "image/jpeg")), to: url)
        try MP4Tags.write(TrackTags(title: "T"), to: url)
        let tags = try MP4Tags.read(url)
        #expect(tags.artist == nil)
        #expect(tags.album == nil)
        #expect(tags.artwork == nil)
        #expect(tags.title == "T")
    }

    // MARK: Writing — structure

    @Test func createsUdtaMetaIlstWhenMissing() throws {
        let url = try Self.write(Self.file(moovFirst: true, hasUdta: false))
        try MP4Tags.write(TrackTags(title: "New"), to: url)
        #expect(try MP4Tags.read(url).title == "New")
        #expect(Self.audioIsReachable(in: try Fixtures.bytes(url)))
    }

    @Test func replacesExistingIlstWithoutDuplicating() throws {
        let items = Self.textItem("©nam", "Old") + Self.textItem("©ART", "Old Artist")
        let url = try Self.write(Self.file(moovFirst: true, items: items))
        try MP4Tags.write(TrackTags(title: "New", artist: "New Artist"), to: url)
        let bytes = try Fixtures.bytes(url)
        let ilsts = bytes.indices.dropLast(3).filter { Array(bytes[$0..<($0 + 4)]) == Self.fourCC("ilst") }
        #expect(ilsts.count == 1)
        let tags = try MP4Tags.read(url)
        #expect(tags.title == "New")
        #expect(tags.artist == "New Artist")
    }

    @Test func unmanagedItemsArePreserved() throws {
        let encoder = Self.textItem("©too", "Lavf61.1.100")
        let url = try Self.write(Self.file(moovFirst: true, items: encoder + Self.textItem("©nam", "Old")))
        try MP4Tags.write(TrackTags(title: "New"), to: url)
        let bytes = try Fixtures.bytes(url)
        let needle = Self.fourCC("©too")
        #expect(bytes.indices.dropLast(3).contains { Array(bytes[$0..<($0 + 4)]) == needle })
    }

    // MARK: Failure safety

    @Test func truncatedFileThrowsAndLeavesOriginalUntouched() throws {
        let whole = Self.file(moovFirst: true, items: Self.textItem("©nam", "Old"))
        let truncated = Array(whole.dropLast(60))
        let url = try Self.write(truncated)
        #expect(throws: (any Error).self) { try MP4Tags.write(TrackTags(title: "New"), to: url) }
        #expect(try Fixtures.bytes(url) == truncated)
    }

    @Test func fileWithoutMoovThrows() throws {
        let url = try Self.write(Self.box("ftyp", Self.fourCC("M4A ") + [0, 0, 0, 0]) + Self.box("mdat", Self.audio))
        #expect(throws: (any Error).self) { try MP4Tags.write(TrackTags(title: "T"), to: url) }
    }

    @Test func noTemporaryFilesAreLeftBehind() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mp4tags-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "track.m4a")
        try Data(Self.file(moovFirst: true)).write(to: url)
        try MP4Tags.write(TrackTags(title: "T"), to: url)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["track.m4a"])
    }
}
