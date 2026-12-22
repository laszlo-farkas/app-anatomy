import Foundation

/// Strict, bounded ZIP32 metadata reader for the private inspection pipeline.
/// No extraction, decompression or payload verification is performed here.
/// Unsupported ZIP dialects are intentionally refused rather than guessed.
/// Format: PKWARE APPNOTE §§4.3.7–4.3.16, 4.4.
enum ArchiveZIPIndex {
    /// Bounded in-memory ZIP32 reader. Larger or ZIP64 containers are
    /// inventoried shallowly rather than extracted without full validation.
    static let maximumArchiveBytes = 256 << 20

    struct Member: Equatable, Sendable {
        let metadata: ArchiveEntryPolicy.Entry
        let method: UInt16
        let crc32: UInt32
        let compressedRange: Range<Int>
        let unixMode: UInt16?
        let extraFieldIDs: [UInt16]
    }

    struct Index: Equatable, Sendable {
        let members: [Member]
        let expandedBytes: UInt64
    }

    enum Rejection: Error, Equatable, Sendable {
        case archiveTooLarge, malformed, unsupportedFormat, ambiguousName
        case inconsistentHeaders, invalidLayout, invalidEntryType
    }

    private struct Central {
        let name: [UInt8]
        let path: String
        let method: UInt16
        let flags: UInt16
        let version: UInt16
        let dateTime: UInt32
        let crc: UInt32
        let compressed: UInt32
        let expanded: UInt32
        let offset: Int
        let mode: UInt16?
        let kind: ArchiveEntryPolicy.Kind
        let extras: [UInt16]
    }

    private struct Bytes {
        let values: Data
        func u16(_ i: Int) -> UInt16 {
            let at = values.startIndex + i
            return UInt16(values[at]) | UInt16(values[at + 1]) << 8
        }
        func slice(_ range: Range<Int>) -> Data.SubSequence {
            values[(values.startIndex + range.lowerBound)..<(values.startIndex + range.upperBound)]
        }
        func u32(_ i: Int) -> UInt32 {
            UInt32(u16(i)) | UInt32(u16(i + 2)) << 16
        }
        func fits(_ start: Int, _ count: Int, before end: Int) -> Bool {
            start >= 0 && count >= 0 && end <= values.count &&
                start <= end && count <= end - start
        }
        func extras(_ start: Int, _ count: Int) throws -> [UInt16] {
            var i = start
            let end = start + count
            var ids: [UInt16] = []
            while i < end {
                guard fits(i, 4, before: end) else { throw Rejection.malformed }
                let id = u16(i), size = Int(u16(i + 2))
                guard fits(i + 4, size, before: end) else { throw Rejection.malformed }
                // ZIP64, alternate Unicode filenames, AES encryption and
                // extended Unix link/attribute encodings require own support.
                guard ![UInt16(0x0001), 0x7075, 0x9901, 0x000d, 0x756e].contains(id) else {
                    throw Rejection.unsupportedFormat
                }
                ids.append(id)
                i += 4 + size
            }
            return ids
        }
    }

    static func parse(_ data: Data, limits: ArchiveEntryPolicy.Limits = .init(),
                      archiveByteLimit: Int = maximumArchiveBytes) throws -> Index {
        guard archiveByteLimit > 0, archiveByteLimit <= maximumArchiveBytes,
              data.count <= archiveByteLimit else { throw Rejection.archiveTooLarge }
        let b = Bytes(values: data)
        let size = b.values.count
        guard size >= 22 else { throw Rejection.malformed }
        // Exactly one end record whose comment ends at EOF. Ambiguous end
        // records, trailing junk, prepended launchers and split ZIPs fail closed.
        var ends: [Int] = []
        for i in stride(from: size - 22, through: max(0, size - 22 - 65535), by: -1) {
            if b.u32(i) == 0x06054b50, Int(b.u16(i + 20)) == size - i - 22 {
                ends.append(i)
                guard ends.count == 1 else { throw Rejection.invalidLayout }
            }
        }
        guard let end = ends.first else { throw Rejection.malformed }
        let count = Int(b.u16(end + 10))
        let centralSize = b.u32(end + 12), centralOffset = b.u32(end + 16)
        guard b.u16(end + 4) == 0, b.u16(end + 6) == 0,
              Int(b.u16(end + 8)) == count, count != 65535,
              centralSize != UInt32.max, centralOffset != UInt32.max else {
            throw Rejection.unsupportedFormat
        }
        guard limits.entries > 0, count <= limits.entries else {
            throw ArchiveEntryPolicy.Rejection.tooManyEntries
        }
        let start = Int(centralOffset)
        guard b.fits(start, Int(centralSize), before: end),
              start + Int(centralSize) == end else { throw Rejection.invalidLayout }
        var entries: [Central] = []
        var cursor = start
        for _ in 0..<count {
            guard b.fits(cursor, 46, before: end), b.u32(cursor) == 0x02014b50 else {
                throw Rejection.malformed
            }
            let nameSize = Int(b.u16(cursor + 28)), extraSize = Int(b.u16(cursor + 30))
            let commentSize = Int(b.u16(cursor + 32))
            guard nameSize > 0, nameSize <= limits.pathBytes,
                  b.fits(cursor + 46, nameSize + extraSize + commentSize, before: end) else {
                throw Rejection.malformed
            }
            let name = Array(b.slice((cursor + 46)..<(cursor + 46 + nameSize)))
            let flags = b.u16(cursor + 8), method = b.u16(cursor + 10)
            let version = b.u16(cursor + 6)
            let packed = b.u32(cursor + 20), expanded = b.u32(cursor + 24)
            let local = b.u32(cursor + 42), crc = b.u32(cursor + 16)
            guard version <= 20, flags & ~UInt16(0x080e) == 0,
                  method == 0 || method == 8,
                  method != 0 || (packed == expanded && flags & 6 == 0),
                  packed != UInt32.max, expanded != UInt32.max, local != UInt32.max,
                  b.u16(cursor + 34) == 0 else { throw Rejection.unsupportedFormat }
            guard (flags & 0x0800 != 0 || name.allSatisfy({ $0 < 128 })),
                  let path = String(bytes: name, encoding: .utf8) else { throw Rejection.ambiguousName }
            let host = b.u16(cursor + 4) >> 8, attr = b.u32(cursor + 38)
            let mode: UInt16? = host == 3 || host == 19 ? UInt16(attr >> 16) : nil
            let kind: ArchiveEntryPolicy.Kind
            switch mode.map({ $0 & 0xf000 }) {
            case 0x4000: kind = .directory
            case 0x8000: kind = .regularFile
            case 0xa000: kind = .symbolicLink
            case 0, nil:
                guard host == 0 || host == 3 || host == 19 else { throw Rejection.invalidEntryType }
                kind = path.hasSuffix("/") ? .directory : .regularFile
            default: throw Rejection.invalidEntryType
            }
            guard (kind == .directory) == path.hasSuffix("/"),
                  kind != .directory || (packed == 0 && expanded == 0 && crc == 0 && method == 0),
                  kind != .symbolicLink || (expanded > 0 && UInt64(expanded) <= UInt64(max(0, limits.pathBytes))),
                  attr & 0x08 == 0,
                  attr & 0x10 == 0 || kind == .directory else { throw Rejection.invalidEntryType }
            let extraIDs = try b.extras(cursor + 46 + nameSize, extraSize)
            entries.append(Central(name: name, path: path, method: method, flags: flags,
                                   version: version, dateTime: b.u32(cursor + 12),
                                   crc: crc, compressed: packed, expanded: expanded, offset: Int(local),
                                   mode: mode, kind: kind, extras: extraIDs))
            cursor += 46 + nameSize + extraSize + commentSize
        }
        guard cursor == end else { throw Rejection.invalidLayout }
        // Links are treated as leaves at this stage, before target bytes have
        // been decoded/CRC checked by a separate payload reader.
        let plan = try ArchiveEntryPolicy.plan(entries.map {
            .init(path: $0.path, kind: $0.kind == .symbolicLink ? .regularFile : $0.kind,
                  expandedBytes: UInt64($0.expanded))
        }, limits: limits)
        // Local records must exactly tile the region before the central
        // directory. This rejects overlapping ranges, alias offsets and hidden
        // local records. The central directory may use a different order.
        let ordered = entries.indices.sorted { entries[$0].offset < entries[$1].offset }
        var previousEnd = 0
        var members: [Int: Member] = [:]
        for (position, index) in ordered.enumerated() {
            let item = entries[index], local = item.offset
            let next = position + 1 < ordered.count ? entries[ordered[position + 1]].offset : start
            guard local == previousEnd, next <= start,
                  b.fits(local, 30, before: next), b.u32(local) == 0x04034b50 else {
                throw Rejection.invalidLayout
            }
            guard b.u16(local + 4) == item.version, b.u16(local + 6) == item.flags,
                  b.u16(local + 8) == item.method, b.u32(local + 10) == item.dateTime else {
                throw Rejection.inconsistentHeaders
            }
            let usesDescriptor = item.flags & 8 != 0
            let pairs = [(b.u32(local + 14), item.crc), (b.u32(local + 18), item.compressed),
                         (b.u32(local + 22), item.expanded)]
            guard pairs.allSatisfy({ $0.0 == $0.1 || (usesDescriptor && $0.0 == 0) }) else {
                throw Rejection.inconsistentHeaders
            }
            let n = Int(b.u16(local + 26)), x = Int(b.u16(local + 28))
            guard n == item.name.count, b.fits(local + 30, n + x, before: next),
                  b.slice((local + 30)..<(local + 30 + n)).elementsEqual(item.name) else {
                throw Rejection.inconsistentHeaders
            }
            let localExtras = try b.extras(local + 30 + n, x)
            let payload = local + 30 + n + x
            guard b.fits(payload, Int(item.compressed), before: next) else { throw Rejection.invalidLayout }
            let payloadEnd = payload + Int(item.compressed)
            if usesDescriptor {
                // Use the physical record boundary, not the CRC value, to
                // distinguish signed and unsigned 32-bit descriptors.
                let remaining = next - payloadEnd
                guard remaining == 12 || remaining == 16 else { throw Rejection.invalidLayout }
                let descriptor = payloadEnd + (remaining == 16 ? 4 : 0)
                guard (remaining == 12 || b.u32(payloadEnd) == 0x08074b50),
                      b.u32(descriptor) == item.crc, b.u32(descriptor + 4) == item.compressed,
                      b.u32(descriptor + 8) == item.expanded else { throw Rejection.inconsistentHeaders }
            } else if payloadEnd != next { throw Rejection.invalidLayout }
            members[index] = Member(metadata: .init(path: plan.entries[index].path, kind: item.kind,
                                                    expandedBytes: UInt64(item.expanded)),
                                    method: item.method, crc32: item.crc,
                                    compressedRange: payload..<payloadEnd, unixMode: item.mode,
                                    extraFieldIDs: Array(Set(item.extras + localExtras)).sorted())
            previousEnd = next
        }
        guard previousEnd == start else { throw Rejection.invalidLayout }
        return Index(members: try entries.indices.map {
            guard let member = members[$0] else { throw Rejection.invalidLayout }
            return member
        }, expandedBytes: plan.expandedBytes)
    }
}
