public import Foundation
import ByteKit

public enum MP4TagsError: Error, Equatable, Sendable {
    case truncated
    case missingMoov
    case offsetOverflow
}

/// iTunes-style metadata (`moov/udta/meta/ilst`) of an MP4 / M4A file.
///
/// Writing rebuilds only `moov` and streams everything else (`mdat` included) through untouched.
/// When `moov` sits before the media data, the chunk offsets (`stco` / `co64`) are shifted by the size change.
public enum MP4Tags {
    // MARK: Public API

    public static func read(_ url: URL) throws -> TrackTags {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let moov = try scan(handle, stopAtMoov: true).moov else { throw MP4TagsError.missingMoov }
        let bytes = try readBox(moov, from: handle)
        guard let ilst = try ilstPayload(inMoov: Array(bytes[moov.header...])) else { return TrackTags() }
        return try parse(ilst: ilst)
    }

    public static func write(_ tags: TrackTags, to url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let layout = try scan(input, stopAtMoov: false)
        guard let moov = layout.moov else { throw MP4TagsError.missingMoov }

        let oldBytes = try readBox(moov, from: input)
        let payload = Array(oldBytes[moov.header...])
        let newPayload = try updateChild(payload, type: "udta") { udta in
            try updateChild(udta ?? [], type: "meta") { meta in
                var body = meta.map { Array($0.dropFirst(4)) } ?? []
                if try !atoms(body, in: 0..<body.count).contains(where: { $0.type == "hdlr" }) { body = hdlr + body }
                body = try updateChild(body, type: "ilst") { ilst in try newIlst(replacingManagedIn: ilst ?? [], with: tags) }
                return [0, 0, 0, 0] + body
            }
        }
        var newMoov = box("moov", newPayload)
        try shiftChunkOffsets(in: &newMoov, movedFrom: moov.start, by: newMoov.count - moov.length)

        let temp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let output = try FileHandle(forWritingTo: temp)
            defer { try? output.close() }
            try copy(input, from: 0, to: moov.start, into: output)
            try output.write(contentsOf: newMoov)
            try copy(input, from: moov.start + moov.length, to: layout.fileSize, into: output)
            try output.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    // MARK: Box scanning (file level)

    private struct TopBox {
        var start: Int
        var header: Int
        var length: Int
    }

    private struct Layout {
        var moov: TopBox?
        var fileSize: Int
    }

    /// Walks the top-level boxes. A box that overruns the file throws, unless the scan stops at `moov` first.
    private static func scan(_ handle: FileHandle, stopAtMoov: Bool) throws -> Layout {
        let size = Int(try handle.seekToEnd())
        var offset = 0
        var moov: TopBox?
        while offset < size {
            guard size - offset >= 8 else { throw MP4TagsError.truncated }
            try handle.seek(toOffset: UInt64(offset))
            let head = try handle.readExactly(8)
            var length = u32(head, 0)
            var header = 8
            if length == 1 {
                let wide = try handle.readExactly(8)
                length = wide.reduce(0) { $0 << 8 | Int($1) }
                header = 16
            } else if length == 0 {
                length = size - offset
            }
            guard length >= header, offset + length <= size else { throw MP4TagsError.truncated }
            if latin1(head[4..<8]) == "moov" {
                moov = TopBox(start: offset, header: header, length: length)
                if stopAtMoov { break }
            }
            offset += length
        }
        return Layout(moov: moov, fileSize: size)
    }

    private static func readBox(_ box: TopBox, from handle: FileHandle) throws -> [UInt8] {
        try handle.seek(toOffset: UInt64(box.start))
        return try handle.readExactly(box.length)
    }

    private static func copy(_ input: FileHandle, from start: Int, to end: Int, into output: FileHandle) throws {
        try input.seek(toOffset: UInt64(start))
        var remaining = end - start
        while remaining > 0 {
            guard let chunk = try input.read(upToCount: min(1 << 20, remaining)), !chunk.isEmpty else { throw MP4TagsError.truncated }
            try output.write(contentsOf: chunk)
            remaining -= chunk.count
        }
    }

    // MARK: Box parsing (in memory)

    private struct Atom {
        var type: String
        var start: Int
        var header: Int
        var end: Int
        var payload: Range<Int> { (start + header)..<end }
    }

    private static func atoms(_ bytes: [UInt8], in range: Range<Int>) throws -> [Atom] {
        var result: [Atom] = []
        var offset = range.lowerBound
        while offset + 8 <= range.upperBound {
            var length = u32(bytes, offset)
            var header = 8
            if length == 1 {
                guard offset + 16 <= range.upperBound else { throw MP4TagsError.truncated }
                length = bytes[(offset + 8)..<(offset + 16)].reduce(0) { $0 << 8 | Int($1) }
                header = 16
            } else if length == 0 {
                length = range.upperBound - offset
            }
            guard length >= header, offset + length <= range.upperBound else { throw MP4TagsError.truncated }
            result.append(Atom(type: latin1(bytes[(offset + 4)..<(offset + 8)]), start: offset, header: header, end: offset + length))
            offset += length
        }
        return result
    }

    /// Rebuilds `payload` with its first child of `type` replaced by `build(existing payload)` (appended when absent).
    private static func updateChild(_ payload: [UInt8], type: String,
                                    _ build: (_ existing: [UInt8]?) throws -> [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []
        var replaced = false
        var cursor = 0
        for atom in try atoms(payload, in: 0..<payload.count) {
            if !replaced, atom.type == type {
                out += box(type, try build(Array(payload[atom.payload])))
                replaced = true
            } else {
                out += payload[atom.start..<atom.end]
            }
            cursor = atom.end
        }
        out += payload[cursor...]
        if !replaced { out += box(type, try build(nil)) }
        return out
    }

    private static func ilstPayload(inMoov payload: [UInt8]) throws -> [UInt8]? {
        guard let udta = try atoms(payload, in: 0..<payload.count).first(where: { $0.type == "udta" }) else { return nil }
        let udtaBytes = Array(payload[udta.payload])
        guard let meta = try atoms(udtaBytes, in: 0..<udtaBytes.count).first(where: { $0.type == "meta" }),
              meta.payload.count >= 4 else { return nil }
        let metaBytes = Array(udtaBytes[meta.payload].dropFirst(4))
        guard let ilst = try atoms(metaBytes, in: 0..<metaBytes.count).first(where: { $0.type == "ilst" }) else { return nil }
        return Array(metaBytes[ilst.payload])
    }

    // MARK: Chunk offsets

    private static let containers: Set<String> = ["trak", "mdia", "minf", "stbl"]

    /// Media data that lives after the old `moov` start moves by `delta` whenever `moov` changes size.
    private static func shiftChunkOffsets(in moov: inout [UInt8], movedFrom boundary: Int, by delta: Int) throws {
        guard delta != 0 else { return }
        func walk(_ range: Range<Int>) throws {
            for atom in try atoms(moov, in: range) {
                if containers.contains(atom.type) {
                    try walk(atom.payload)
                } else if atom.type == "stco" || atom.type == "co64" {
                    try patch(atom)
                }
            }
        }
        func patch(_ atom: Atom) throws {
            let wide = atom.type == "co64"
            let width = wide ? 8 : 4
            let table = atom.payload.lowerBound
            guard atom.payload.count >= 8 else { throw MP4TagsError.truncated }
            let count = u32(moov, table + 4)
            guard atom.payload.count >= 8 + count * width else { throw MP4TagsError.truncated }
            for i in 0..<count {
                let at = table + 8 + i * width
                let value = moov[at..<(at + width)].reduce(0) { $0 << 8 | Int($1) }
                guard value >= boundary else { continue }
                let shifted = value + delta
                guard shifted >= 0, wide || shifted <= Int(UInt32.max) else { throw MP4TagsError.offsetOverflow }
                for b in 0..<width { moov[at + b] = UInt8(truncatingIfNeeded: shifted >> (8 * (width - 1 - b))) }
            }
        }
        let header = u32(moov, 0) == 1 ? 16 : 8
        try walk(header..<moov.count)
    }

    // MARK: ilst items

    private static let freeformMean = "com.apple.iTunes"
    private static let managedTypes: Set<String> = ["©nam", "©ART", "©alb", "aART", "©gen", "gnre", "©cmt", "©wrt", "©day",
                                                    "trkn", "disk", "tmpo", "covr"]
    private static let managedFreeform: Set<String> = ["LABEL", "INITIALKEY", "ISRC", "REMIXER", "BPM"]

    private static let hdlr: [UInt8] = box("hdlr", [0, 0, 0, 0, 0, 0, 0, 0] + Array("mdir".utf8) + Array("appl".utf8)
                                           + [UInt8](repeating: 0, count: 8) + [0])

    private static func freeformName(_ item: Atom, in bytes: [UInt8]) throws -> String? {
        let children = try atoms(bytes, in: item.payload)
        guard let name = children.first(where: { $0.type == "name" }), name.payload.count > 4 else { return nil }
        return String(decoding: bytes[(name.payload.lowerBound + 4)..<name.payload.upperBound], as: UTF8.self)
    }

    private static func newIlst(replacingManagedIn existing: [UInt8], with tags: TrackTags) throws -> [UInt8] {
        var kept: [UInt8] = []
        for item in try atoms(existing, in: 0..<existing.count) {
            var managed = managedTypes.contains(item.type)
            if item.type == "----", let name = try freeformName(item, in: existing) { managed = managedFreeform.contains(name) }
            if !managed { kept += existing[item.start..<item.end] }
        }
        return kept + items(for: tags)
    }

    private static func dataBox(_ flag: UInt32, _ value: [UInt8]) -> [UInt8] {
        box("data", be32(Int(flag)) + [0, 0, 0, 0] + value)
    }

    private static func textItem(_ type: String, _ value: String?) -> [UInt8] {
        guard let value = value?.nilIfBlank else { return [] }
        return box(type, dataBox(1, Array(value.utf8)))
    }

    private static func freeformItem(_ name: String, _ value: String?) -> [UInt8] {
        guard let value = value?.nilIfBlank else { return [] }
        return box("----", box("mean", [0, 0, 0, 0] + Array(freeformMean.utf8))
            + box("name", [0, 0, 0, 0] + Array(name.utf8)) + dataBox(1, Array(value.utf8)))
    }

    private static func items(for tags: TrackTags) -> [UInt8] {
        var out: [UInt8] = []
        out += textItem("©nam", tags.title)
        out += textItem("©ART", tags.artist)
        out += textItem("©alb", tags.album)
        out += textItem("aART", tags.albumArtist)
        out += textItem("©gen", tags.genre)
        out += textItem("©cmt", tags.comment)
        out += textItem("©wrt", tags.composer)
        out += textItem("©day", tags.year)
        if let track = tags.trackNumber { out += box("trkn", dataBox(0, [0, 0] + be16(track) + be16(0) + [0, 0])) }
        if let disc = tags.discNumber { out += box("disk", dataBox(0, [0, 0] + be16(disc) + be16(0))) }
        if let bpm = tags.bpm {
            out += box("tmpo", dataBox(21, be16(Int(bpm.rounded()))))
            if bpm.rounded() != bpm { out += freeformItem("BPM", TrackTags.formatBPM(bpm)) }
        }
        out += freeformItem("LABEL", tags.label)
        out += freeformItem("INITIALKEY", tags.key)
        out += freeformItem("ISRC", tags.isrc)
        out += freeformItem("REMIXER", tags.remixer)
        if let art = tags.artwork {
            let flag: UInt32 = art.mimeType.lowercased() == "image/png" ? 14 : 13
            out += box("covr", dataBox(flag, [UInt8](art.data)))
        }
        return out
    }

    private static func parse(ilst: [UInt8]) throws -> TrackTags {
        var tags = TrackTags()
        var fractionalBPM: Double?
        var integerBPM: Double?
        for item in try atoms(ilst, in: 0..<ilst.count) {
            guard let data = try atoms(ilst, in: item.payload).first(where: { $0.type == "data" }), data.payload.count >= 8 else { continue }
            let flag = u32(ilst, data.payload.lowerBound) & 0xFF_FFFF
            let value = Array(ilst[(data.payload.lowerBound + 8)..<data.payload.upperBound])
            let text = decodeText(value, flag: flag)
            switch item.type {
            case "©nam": tags.title = text
            case "©ART": tags.artist = text
            case "©alb": tags.album = text
            case "aART": tags.albumArtist = text
            case "©gen": tags.genre = text
            case "©cmt": tags.comment = text
            case "©wrt": tags.composer = text
            case "©day": tags.year = text
            case "trkn" where value.count >= 4: tags.trackNumber = nonZero(Int(value[2]) << 8 | Int(value[3]))
            case "disk" where value.count >= 4: tags.discNumber = nonZero(Int(value[2]) << 8 | Int(value[3]))
            case "tmpo" where value.count >= 2: integerBPM = nonZero(Int(value[0]) << 8 | Int(value[1])).map(Double.init)
            case "covr" where tags.artwork == nil:
                tags.artwork = .init(data: Data(value), mimeType: imageMime(flag: flag, bytes: value))
            case "----":
                switch try freeformName(item, in: ilst) {
                case "LABEL": tags.label = text
                case "INITIALKEY": tags.key = text
                case "ISRC": tags.isrc = text
                case "REMIXER": tags.remixer = text
                case "BPM": fractionalBPM = text.flatMap(Double.init)
                default: break
                }
            default: break
            }
        }
        tags.bpm = fractionalBPM ?? integerBPM
        return tags
    }

    private static func decodeText(_ value: [UInt8], flag: Int) -> String? {
        let text = flag == 2 ? String(bytes: value, encoding: .utf16BigEndian) : String(bytes: value, encoding: .utf8)
        return text?.nilIfBlank
    }

    private static func imageMime(flag: Int, bytes: [UInt8]) -> String {
        switch flag {
        case 14: "image/png"
        case 13: "image/jpeg"
        default: bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
        }
    }

    private static func nonZero(_ v: Int) -> Int? { v == 0 ? nil : v }

    // MARK: Byte helpers

    /// Four-character codes are Latin-1 (`©nam` is A9 6E 61 6D), so UTF-8 coding would corrupt them.
    private static func fourCC(_ type: String) -> [UInt8] { type.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } }
    private static func latin1(_ bytes: some Sequence<UInt8>) -> String { String(bytes.map { Character(Unicode.Scalar($0)) }) }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    private static func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }
    private static func u32(_ bytes: [UInt8], _ offset: Int) -> Int { bytes[offset..<(offset + 4)].reduce(0) { $0 << 8 | Int($1) } }
    private static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] { be32(8 + payload.count) + fourCC(type) + payload }
}
