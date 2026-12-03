import CryptoKit
import Foundation

/// Reads the code directory out of an embedded signature, because no public API hands it over.
///
/// `SecCodeCopySigningInformation` answers who signed and whether it verifies, but the shape of
/// the seal itself — the version, the page size, how many pages were hashed, how many special
/// slots were used — is only in the bytes. Those are the numbers a developer comparing two
/// builds actually wants, so they are parsed here.
///
/// The same rule as the Mach-O parser applies and for the same reason: every offset and count
/// in this structure is a claim the file makes about itself, and none of them is believed before
/// it has been checked against the region it must fit inside. Nothing is mapped, loaded or run.
enum CodeDirectoryReader {
    enum ReadError: LocalizedError {
        case malformed
        case noSignature
        var errorDescription: String? {
            switch self {
            case .malformed: "The embedded signature could not be read."
            case .noSignature: "The file carries no embedded code signature."
            }
        }
    }

    struct Result: Sendable {
        let architecture: String?
        let directories: [SignatureCodeDirectory]
        let cmsByteCount: Int?
        let hasRequirementsBlob: Bool
        let hasEntitlementsBlob: Bool
    }

    /// The code directories of one file, from the slice the system itself chose.
    ///
    /// A universal binary is signed once per slice, and the slices disagree by design: each has
    /// its own hash of its own bytes. Averaging them would be meaningless, so one is reported
    /// and named. The one reported is the slice whose hash the system already told us it uses —
    /// which is what makes the numbers here belong to the same signature as everything else on
    /// screen — falling back to a named preference, and then to the first readable slice.
    static func read(at url: URL, matching cdHash: String? = nil,
                     preferring architecture: String? = nil) throws -> Result {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let images = try images(in: handle, length: length)
        guard !images.isEmpty else { throw ReadError.noSignature }
        var results: [Result] = []
        var failure: Error?
        for image in images {
            do { results.append(try read(image, in: handle, length: length)) } catch { failure = error }
        }
        guard !results.isEmpty else { throw failure ?? ReadError.noSignature }
        if let cdHash, let match = results.first(where: { result in
            result.directories.contains { $0.cdHash.caseInsensitiveCompare(cdHash) == .orderedSame }
        }) { return match }
        if let architecture, let match = results.first(where: { $0.architecture == architecture }) { return match }
        return results[0]
    }

    private struct Image {
        let architecture: String
        let offset: UInt64
        let size: UInt64
    }

    private static func read(_ image: Image, in handle: FileHandle, length: UInt64) throws -> Result {
        guard let region = try signatureRegion(of: image, in: handle) else { throw ReadError.noSignature }
        guard region.size >= 8, region.size <= 64 * 1024 * 1024,
              region.offset <= length, region.size <= length - region.offset else { throw ReadError.malformed }
        try handle.seek(toOffset: region.offset)
        let blob = try handle.read(upToCount: Int(region.size)) ?? Data()
        guard blob.count == Int(region.size) else { throw ReadError.malformed }
        return try parse(blob, architecture: image.architecture)
    }

    // MARK: - Super blob

    /// The embedded signature is a super blob: a table of typed sub-blobs at declared offsets.
    static func parse(_ blob: Data, architecture: String?) throws -> Result {
        let reader = Reader(blob)
        guard try reader.word(0) == 0xfade_0cc0 else { throw ReadError.malformed }
        let declared = Int(try reader.word(4))
        let count = Int(try reader.word(8))
        // The index is eight bytes per entry and has to fit inside the blob that declares it.
        guard declared <= blob.count, count >= 0, count <= 128, 12 + count * 8 <= declared else {
            throw ReadError.malformed
        }
        var directories: [SignatureCodeDirectory] = []
        var cmsByteCount: Int?
        var hasRequirements = false
        var hasEntitlements = false
        for index in 0..<count {
            let slot = try reader.word(12 + index * 8)
            let offset = Int(try reader.word(16 + index * 8))
            guard offset >= 0, offset + 8 <= declared else { throw ReadError.malformed }
            let magic = try reader.word(offset)
            let size = Int(try reader.word(offset + 4))
            guard size >= 8, offset + size <= declared else { throw ReadError.malformed }
            switch (slot, magic) {
            case (0, 0xfade_0c02), (0x1000...0x1005, 0xfade_0c02):
                if let directory = try? codeDirectory(blob[(blob.startIndex + offset)..<(blob.startIndex + offset + size)]) {
                    directories.append(directory)
                }
            case (2, _): hasRequirements = true
            case (5, _), (7, _): hasEntitlements = true
            case (0x10000, 0xfade_0b01): cmsByteCount = max(0, size - 8)
            default: break
            }
        }
        guard !directories.isEmpty else { throw ReadError.noSignature }
        // The strongest hash present is the one a current system uses; the others are there for
        // older ones. Marking it here means the interface never has to guess.
        let strongest = directories.map(\.hashRank).max()
        let marked = directories.map {
            SignatureCodeDirectory(version: $0.version, rawFlags: $0.rawFlags, hashType: $0.hashType,
                                   pageSize: $0.pageSize, codeSlots: $0.codeSlots, specialSlots: $0.specialSlots,
                                   cdHash: $0.cdHash, identifier: $0.identifier, teamIdentifier: $0.teamIdentifier,
                                   isPrimary: $0.hashRank == strongest)
        }
        return Result(architecture: architecture, directories: marked, cmsByteCount: cmsByteCount,
                      hasRequirementsBlob: hasRequirements, hasEntitlementsBlob: hasEntitlements)
    }

    /// One code directory blob. Fields past the fixed header only exist at high enough versions.
    private static func codeDirectory(_ bytes: Data) throws -> SignatureCodeDirectory {
        let reader = Reader(bytes)
        let version = try reader.word(8)
        let flags = try reader.word(12)
        let identifierOffset = Int(try reader.word(20))
        let specialSlots = Int(try reader.word(24))
        let codeSlots = Int(try reader.word(28))
        let hashType = try reader.byte(37)
        let pageShift = try reader.byte(39)
        guard specialSlots >= 0, codeSlots >= 0, specialSlots <= 64, pageShift <= 31 else {
            throw ReadError.malformed
        }
        let teamOffset = version >= 0x2_0200 ? Int(try reader.word(48)) : 0
        return SignatureCodeDirectory(
            version: version,
            rawFlags: flags,
            hashType: hashName(hashType),
            pageSize: pageShift == 0 ? 0 : 1 << Int(pageShift),
            codeSlots: codeSlots,
            specialSlots: specialSlots,
            cdHash: hash(bytes, type: hashType),
            identifier: identifierOffset > 0 ? try? reader.string(at: identifierOffset) : nil,
            teamIdentifier: teamOffset > 0 ? try? reader.string(at: teamOffset) : nil,
            isPrimary: false)
    }

    /// The CDHash is the directory's own hash, truncated to twenty bytes — the length the
    /// kernel compares and the length every tool prints.
    private static func hash(_ bytes: Data, type: UInt8) -> String {
        let digest: [UInt8] = switch type {
        case 1: Array(Insecure.SHA1.hash(data: bytes))
        case 4: Array(SHA384.hash(data: bytes))
        default: Array(SHA256.hash(data: bytes))
        }
        return digest.prefix(20).map { String(format: "%02x", $0) }.joined()
    }

    private static func hashName(_ type: UInt8) -> String {
        switch type {
        case 0: "None"
        case 1: "SHA-1"
        case 2: "SHA-256"
        case 3: "SHA-256 (truncated)"
        case 4: "SHA-384"
        default: "Hash type \(type)"
        }
    }

    // MARK: - Locating the signature

    /// The Mach-O images in the file, without parsing anything else about them.
    private static func images(in handle: FileHandle, length: UInt64) throws -> [Image] {
        try handle.seek(toOffset: 0)
        let header = try handle.read(upToCount: 8) ?? Data()
        guard header.count == 8 else { throw ReadError.malformed }
        let magic = big(header, 0)
        let isFat = magic == 0xcafe_babe || magic == 0xcafe_babf || magic == 0xbeba_feca || magic == 0xbfba_feca
        guard isFat else {
            try handle.seek(toOffset: 0)
            let thin = try handle.read(upToCount: 12) ?? Data()
            guard let architecture = architecture(thin) else { throw ReadError.noSignature }
            return [Image(architecture: architecture, offset: 0, size: length)]
        }
        let little = magic == 0xbeba_feca || magic == 0xbfba_feca
        let wide = magic == 0xcafe_babf || magic == 0xbfba_feca
        let count = Int(word(header, 4, little: little))
        let stride = wide ? 32 : 20
        guard count > 0, count <= 128 else { throw ReadError.malformed }
        let table = try handle.read(upToCount: count * stride) ?? Data()
        guard table.count == count * stride else { throw ReadError.malformed }
        var result: [Image] = []
        for index in 0..<count {
            let base = index * stride
            let offset = integer(table, base + 8, wide: wide, little: little)
            let size = integer(table, base + (wide ? 16 : 12), wide: wide, little: little)
            guard offset <= length, size <= length - offset, size >= 12 else { throw ReadError.malformed }
            try handle.seek(toOffset: offset)
            guard let architecture = architecture(try handle.read(upToCount: 12) ?? Data()) else { continue }
            result.append(Image(architecture: architecture, offset: offset, size: size))
        }
        return result
    }

    /// Walks the load commands for `LC_CODE_SIGNATURE` and stops there. No other command is
    /// interpreted, so this stays cheap enough to run on every nested component.
    private static func signatureRegion(of image: Image, in handle: FileHandle) throws -> (offset: UInt64, size: UInt64)? {
        try handle.seek(toOffset: image.offset)
        let bytes = try handle.read(upToCount: 32) ?? Data()
        guard bytes.count == 32 else { throw ReadError.malformed }
        let magic = big(bytes, 0)
        let wide = magic == 0xfeed_facf || magic == 0xcffa_edfe
        let little = magic == 0xcefa_edfe || magic == 0xcffa_edfe
        guard wide || magic == 0xfeed_face || magic == 0xcefa_edfe else { throw ReadError.malformed }
        let headerSize: UInt64 = wide ? 32 : 28
        let count = Int(word(bytes, 16, little: little))
        let commandBytes = Int(word(bytes, 20, little: little))
        guard count > 0, count <= 16_384, commandBytes > 0, commandBytes <= 16 * 1024 * 1024,
              UInt64(commandBytes) <= image.size - headerSize else { throw ReadError.malformed }
        try handle.seek(toOffset: image.offset + headerSize)
        let raw = try handle.read(upToCount: commandBytes) ?? Data()
        guard raw.count == commandBytes else { throw ReadError.malformed }
        var cursor = 0
        for _ in 0..<count {
            guard cursor + 8 <= commandBytes else { throw ReadError.malformed }
            let command = word(raw, cursor, little: little)
            let length = Int(word(raw, cursor + 4, little: little))
            guard length >= 8, length % 4 == 0, length <= commandBytes - cursor else { throw ReadError.malformed }
            if command == 0x1d {
                guard length >= 16 else { throw ReadError.malformed }
                let dataOffset = UInt64(word(raw, cursor + 8, little: little))
                let dataSize = UInt64(word(raw, cursor + 12, little: little))
                guard dataSize > 0 else { return nil }
                return (image.offset + dataOffset, dataSize)
            }
            cursor += length
        }
        return nil
    }

    private static func architecture(_ bytes: Data) -> String? {
        guard bytes.count >= 12 else { return nil }
        let magic = big(bytes, 0)
        let little = magic == 0xcefa_edfe || magic == 0xcffa_edfe
        guard magic == 0xfeed_face || magic == 0xfeed_facf || little else { return nil }
        let cpu = word(bytes, 4, little: little)
        let subtype = word(bytes, 8, little: little) & 0x00ff_ffff
        switch (cpu, subtype) {
        case (0x0100_000c, 2): return "arm64e"
        case (0x0100_000c, _): return "arm64"
        case (0x0100_0007, _): return "x86_64"
        case (0x0000_000c, _): return "arm"
        case (0x0000_0007, _): return "i386"
        default: return "cpu \(cpu)"
        }
    }

    // MARK: - Bytes

    /// Big-endian reads for the signature structures, which are network order throughout.
    private struct Reader {
        let bytes: Data
        init(_ bytes: Data) { self.bytes = bytes }

        func byte(_ offset: Int) throws -> UInt8 {
            guard offset >= 0, offset < bytes.count else { throw ReadError.malformed }
            return bytes[bytes.startIndex + offset]
        }

        func word(_ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset + 4 <= bytes.count else { throw ReadError.malformed }
            return (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(bytes[bytes.startIndex + offset + $1]) }
        }

        /// A NUL-terminated string that must end inside the blob it was found in.
        func string(at offset: Int) throws -> String {
            guard offset >= 0, offset < bytes.count else { throw ReadError.malformed }
            let start = bytes.startIndex + offset
            guard let end = bytes[start...].firstIndex(of: 0) else { throw ReadError.malformed }
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }
    }

    private static func big(_ bytes: Data, _ offset: Int) -> UInt32 {
        word(bytes, offset, little: false)
    }

    private static func word(_ bytes: Data, _ offset: Int, little: Bool) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        let slice = (0..<4).map { UInt32(bytes[bytes.startIndex + offset + $0]) }
        return little ? slice[0] | slice[1] << 8 | slice[2] << 16 | slice[3] << 24
                      : slice[0] << 24 | slice[1] << 16 | slice[2] << 8 | slice[3]
    }

    private static func integer(_ bytes: Data, _ offset: Int, wide: Bool, little: Bool) -> UInt64 {
        guard wide else { return UInt64(word(bytes, offset, little: little)) }
        let high = UInt64(word(bytes, offset, little: little))
        let low = UInt64(word(bytes, offset + 4, little: little))
        return little ? low << 32 | high : high << 32 | low
    }
}

private extension SignatureCodeDirectory {
    /// Which hash is the stronger one, for choosing the directory a current system uses.
    var hashRank: Int {
        switch hashType {
        case "SHA-384": 4
        case "SHA-256": 3
        case "SHA-256 (truncated)": 2
        case "SHA-1": 1
        default: 0
        }
    }
}
