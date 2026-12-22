import Foundation

/// Reads only headers and load commands; never maps, loads or executes inspected code.
///
/// A malformed binary is an ordinary input here, not an exceptional one: any file on disk can
/// claim to be Mach-O, and the structure is a chain of offsets and counts the file states about
/// itself. Nothing it declares is believed before it is checked, twice — against the length of
/// the file, and against the region the file says the value lives in. The parser therefore reads
/// no byte it has not first proven to be inside a region it is allowed to read, allocates nothing
/// on a declared count alone, and cannot loop on a zero-length command.
struct MachOInspector {
    enum InspectionError: LocalizedError {
        case malformedHeader
        var errorDescription: String? { "Malformed or unsupported Mach-O header or load commands." }
    }

    // MARK: - Architecture pass

    static func architectures(at url: URL) throws -> [String] {
        try header(at: url).architectures
    }

    struct Header: Sendable {
        let architectures: [String]
        let isStaticArchive: Bool
    }

    /// The cheap pass the bundle scan runs on every file: what is it, and for which CPUs.
    static func header(at url: URL) throws -> Header {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let header = try handle.read(upToCount: 8) ?? Data()
        if header == Data("!<arch>\n".utf8) {
            return Header(architectures: [], isStaticArchive: true)
        }
        guard header.count >= 4 else { return Header(architectures: [], isStaticArchive: false) }
        let magic = word(header, 0, little: false)
        if isFat(magic) {
            guard header.count == 8 else { throw InspectionError.malformedHeader }
            let little = magic == 0xbebafeca || magic == 0xbfbafeca
            let wide = magic == 0xcafebabf || magic == 0xbfbafeca
            let count = Int(word(header, 4, little: little))
            let stride = wide ? 32 : 20
            guard count > 0, count <= 128 else { throw InspectionError.malformedHeader }
            let table = try handle.read(upToCount: count * stride) ?? Data()
            guard table.count == count * stride else { throw InspectionError.malformedHeader }
            var result: [String] = []
            var allArchives = true
            for index in 0..<count {
                try Task.checkCancellation()
                let base = index * stride
                let offset = integer(table, base + 8, wide: wide, little: little)
                let size = integer(table, base + (wide ? 16 : 12), wide: wide, little: little)
                guard offset >= UInt64(8 + table.count), offset <= length, size <= length - offset,
                      size >= 8 else { throw InspectionError.malformedHeader }
                try handle.seek(toOffset: offset)
                let slice = try handle.read(upToCount: Int(min(size, 32))) ?? Data()
                let declared = name(word(table, base, little: little), word(table, base + 4, little: little))
                let architecture: String
                if slice.starts(with: Data("!<arch>\n".utf8)) {
                    // Universal static archives carry architectures in the fat table.
                    // Archive members are not Mach-O load-command regions.
                    architecture = declared
                } else {
                    allArchives = false
                    guard let detected = try thin(slice), detected == declared else { throw InspectionError.malformedHeader }
                    architecture = detected
                }
                if !result.contains(architecture) { result.append(architecture) }
            }
            return Header(architectures: result, isStaticArchive: allArchives)
        }
        try handle.seek(toOffset: 0)
        return Header(architectures: try thin(handle.read(upToCount: 32) ?? Data()).map { [$0] } ?? [], isStaticArchive: false)
    }

    // MARK: - Full analysis

    /// The deep pass: header, load commands, dependencies, segments, runtime and security traits.
    ///
    /// Dependencies are resolved against the bundle the binary sits in, so an install name that
    /// begins with `@rpath` can be reported as the file it actually reaches.
    static func details(at url: URL, inspectionRoot: URL? = nil) throws -> MachOBinary {
        if let inspectionRoot, !MachODependencyResolver.contained(url, in: inspectionRoot) {
            throw CocoaError(.fileReadNoPermission)
        }
        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let inspected = try header(at: url)
        guard !inspected.isStaticArchive, !inspected.architectures.isEmpty else {
            return MachOBinary(url: url, fileSize: fileSize, isUniversal: false, slices: [])
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let regions = try regions(in: handle, length: length)
        let resolver = MachODependencyResolver(binary: url, inspectionRoot: inspectionRoot)
        var slices: [MachOBinary.Slice] = []
        for region in regions.ranges {
            try Task.checkCancellation()
            slices.append(try slice(in: handle, at: region.offset, size: region.size, resolver: resolver))
        }
        return MachOBinary(url: url, fileSize: fileSize, isUniversal: regions.isFat, slices: slices)
    }

    /// The byte ranges holding Mach-O images: one per fat slice, or the whole file when thin.
    private static func regions(in handle: FileHandle, length: UInt64) throws -> (isFat: Bool, ranges: [(offset: UInt64, size: UInt64)]) {
        try handle.seek(toOffset: 0)
        let header = try handle.read(upToCount: 8) ?? Data()
        guard header.count == 8 else { throw InspectionError.malformedHeader }
        let magic = word(header, 0, little: false)
        guard isFat(magic) else { return (false, [(0, length)]) }
        let little = magic == 0xbebafeca || magic == 0xbfbafeca
        let wide = magic == 0xcafebabf || magic == 0xbfbafeca
        let count = Int(word(header, 4, little: little))
        let stride = wide ? 32 : 20
        guard count > 0, count <= 128 else { throw InspectionError.malformedHeader }
        let table = try handle.read(upToCount: count * stride) ?? Data()
        guard table.count == count * stride else { throw InspectionError.malformedHeader }
        var ranges: [(UInt64, UInt64)] = []
        for index in 0..<count {
            let base = index * stride
            let offset = integer(table, base + 8, wide: wide, little: little)
            let size = integer(table, base + (wide ? 16 : 12), wide: wide, little: little)
            guard offset <= length, size <= length - offset else { throw InspectionError.malformedHeader }
            ranges.append((offset, size))
        }
        return (true, ranges)
    }

    /// Parses one Mach-O image out of the region the fat table, or the file itself, points at.
    private static func slice(in handle: FileHandle, at offset: UInt64, size: UInt64,
                              resolver: MachODependencyResolver) throws -> MachOBinary.Slice {
        try handle.seek(toOffset: offset)
        let bytes = try handle.read(upToCount: Int(min(size, 32))) ?? Data()
        guard let architecture = try thin(bytes) else { throw InspectionError.malformedHeader }
        let magic = word(bytes, 0, little: false)
        let wide = magic == 0xfeedfacf || magic == 0xcffaedfe
        let little = magic == 0xcefaedfe || magic == 0xcffaedfe
        let image = Bytes(bytes, little: little)
        let headerSize = wide ? 32 : 28
        let cpuType = try image.word(4)
        let cpuSubtype = try image.word(8)
        let fileType = try image.word(12)
        let count = Int(try image.word(16))
        let commandBytes = Int(try image.word(20))
        let rawFlags = try image.word(24)
        guard count <= 16_384, commandBytes <= 16 * 1024 * 1024,
              UInt64(headerSize) <= size, UInt64(commandBytes) <= size - UInt64(headerSize)
        else { throw InspectionError.malformedHeader }
        try handle.seek(toOffset: offset + UInt64(headerSize))
        let raw = try handle.read(upToCount: commandBytes) ?? Data()
        guard raw.count == commandBytes else { throw InspectionError.malformedHeader }
        let region = Bytes(raw, little: little)

        var dependencies: [MachOBinary.Dependency] = []
        var searchPaths: [String] = []
        var segments: [MachOBinary.Segment] = []
        var summaries: [MachOBinary.LoadCommand] = []
        var identifier: String?
        var dynamicLinker: String?
        var platform: String?
        var minimumOS: String?
        var sdk: String?
        var sourceVersion: String?
        var uuid: String?
        var tools: [String] = []
        var buildSource: String?
        var codeSignatureBytes: UInt64?
        var encryption = EvidenceState.unknown
        var symbolCount: Int?
        var symbolTable: MachOBinary.SymbolTableLocation?
        var localCount = 0
        var definedCount = 0
        var undefinedCount = 0

        var cursor = 0
        for index in 0..<count {
            try Task.checkCancellation()
            guard cursor <= region.count - 8 else { throw InspectionError.malformedHeader }
            let command = try region.word(cursor)
            let length = Int(try region.word(cursor + 4))
            // A command shorter than its own header, or one that is not a whole number of
            // words, would let the cursor stall or step into the middle of a field.
            guard length >= 8, length % (wide ? 8 : 4) == 0, length <= region.count - cursor
            else { throw InspectionError.malformedHeader }
            let body = Bytes(raw[cursor..<(cursor + length)], little: little)
            var detail: String?

            switch command {
            case let value where dependencyKinds[value] != nil:
                guard length >= 24 else { throw InspectionError.malformedHeader }
                let installName = try body.string(from: Int(try body.word(8)))
                let dependency = MachOBinary.Dependency(
                    installName: installName, kind: dependencyKinds[value]!,
                    currentVersion: version(try body.word(16)),
                    compatibilityVersion: version(try body.word(20)),
                    classification: .unresolved, resolvedPath: nil, resolution: [])
                dependencies.append(dependency)
                detail = installName
            case 0xd: // LC_ID_DYLIB: what this library calls itself.
                guard length >= 24 else { throw InspectionError.malformedHeader }
                identifier = try body.string(from: Int(try body.word(8)))
                detail = identifier
            case 0x8000001c: // LC_RPATH
                guard length >= 12 else { throw InspectionError.malformedHeader }
                let path = try body.string(from: Int(try body.word(8)))
                searchPaths.append(path)
                detail = path
            case 0xe: // LC_LOAD_DYLINKER
                guard length >= 12 else { throw InspectionError.malformedHeader }
                dynamicLinker = try body.string(from: Int(try body.word(8)))
                detail = dynamicLinker
            case 0x1, 0x19: // LC_SEGMENT, LC_SEGMENT_64
                let segment = try segment(in: body, wide: command == 0x19, length: length)
                segments.append(segment)
                detail = "\(segment.name), \(segment.sections.count) section\(segment.sections.count == 1 ? "" : "s")"
            case 0x32: // LC_BUILD_VERSION
                guard length >= 24 else { throw InspectionError.malformedHeader }
                let toolCount = Int(try body.word(20))
                guard toolCount <= (length - 24) / 8 else { throw InspectionError.malformedHeader }
                let identifier = try body.word(8)
                platform = platforms[identifier] ?? "Platform \(identifier)"
                minimumOS = version(try body.word(12))
                sdk = version(try body.word(16))
                buildSource = "LC_BUILD_VERSION"
                tools = try (0..<toolCount).map { index in
                    let tool = try body.word(24 + index * 8)
                    return "\(toolNames[tool] ?? "Tool \(tool)") \(version(try body.word(28 + index * 8)))"
                }
                detail = "\(platform ?? "") \(minimumOS ?? "")"
            case 0x24, 0x25, 0x2f, 0x30: // LC_VERSION_MIN_*, the pre-2018 form.
                guard length >= 16 else { throw InspectionError.malformedHeader }
                platform = [0x24: "macOS", 0x25: "iOS", 0x2f: "tvOS", 0x30: "watchOS"][command]
                minimumOS = version(try body.word(8))
                sdk = version(try body.word(12))
                buildSource = commandNames[command]
                detail = "\(platform ?? "") \(minimumOS ?? "")"
            case 0x1b: // LC_UUID
                guard length >= 24 else { throw InspectionError.malformedHeader }
                uuid = try body.uuid(8)
                detail = uuid
            case 0x2a: // LC_SOURCE_VERSION
                guard length >= 16 else { throw InspectionError.malformedHeader }
                sourceVersion = sourceVersionText(try body.quad(8))
                detail = sourceVersion
            case 0x1d: // LC_CODE_SIGNATURE
                guard length >= 16 else { throw InspectionError.malformedHeader }
                codeSignatureBytes = UInt64(try body.word(12))
                detail = FileSize.string(Int64(codeSignatureBytes ?? 0))
            case 0x21, 0x2c: // LC_ENCRYPTION_INFO, LC_ENCRYPTION_INFO_64
                guard length >= 20 else { throw InspectionError.malformedHeader }
                encryption = try body.word(16) == 0 ? .no : .yes
                detail = encryption == .yes ? "Encrypted region declared" : "Not encrypted"
            case 0x2: // LC_SYMTAB
                guard length >= 24 else { throw InspectionError.malformedHeader }
                symbolCount = Int(try body.word(12))
                symbolTable = .init(symbolOffset: try body.word(8), symbolCount: try body.word(12),
                                    stringOffset: try body.word(16), stringSize: try body.word(20))
                detail = "\(symbolCount ?? 0) symbols"
            case 0xb: // LC_DYSYMTAB
                guard length >= 32 else { throw InspectionError.malformedHeader }
                localCount = Int(try body.word(12))
                definedCount = Int(try body.word(20))
                undefinedCount = Int(try body.word(28))
                detail = "\(definedCount) defined, \(undefinedCount) undefined"
            case 0x80000028: // LC_MAIN
                guard length >= 24 else { throw InspectionError.malformedHeader }
                detail = String(format: "Entry point at offset 0x%llx", try body.quad(8))
            default:
                detail = nil
            }

            summaries.append(.init(index: index, name: commandNames[command] ?? String(format: "Unknown (0x%08x)", command),
                                   value: command, bytes: length, detail: detail))
            cursor += length
        }
        // The header states both how many commands there are and how many bytes they occupy.
        // Anything left over means one of the two is wrong, and the rest cannot be trusted.
        guard cursor == commandBytes else { throw InspectionError.malformedHeader }

        let resolved = resolver.resolve(dependencies, searchPaths: searchPaths)
        let header = MachOBinary.Header(
            magic: magicName(wide: wide), is64Bit: wide, isLittleEndian: little,
            cpuType: cpuType, cpuSubtype: cpuSubtype,
            cpuTypeName: cpuTypeName(cpuType), cpuSubtypeName: cpuSubtypeName(cpuType, cpuSubtype),
            fileType: .init(value: fileType), loadCommandCount: count, loadCommandBytes: commandBytes,
            rawFlags: rawFlags, flags: flags(rawFlags))
        return MachOBinary.Slice(
            architecture: architecture, offset: offset, size: size, header: header,
            build: .init(platform: platform, minimumOS: minimumOS, sdk: sdk, sourceVersion: sourceVersion,
                         uuid: uuid, tools: tools, source: buildSource),
            identifier: identifier, dependencies: resolved,
            runtimeSearchPaths: resolver.searchPaths(searchPaths), dynamicLinker: dynamicLinker,
            segments: segments,
            symbols: symbolCount.map { .init(total: $0, localCount: localCount, definedExternalCount: definedCount, undefinedCount: undefinedCount) },
            symbolTable: symbolTable,
            security: .init(hasCodeSignature: codeSignatureBytes != nil, codeSignatureBytes: codeSignatureBytes,
                            isPositionIndependent: rawFlags & 0x200000 != 0,
                            allowsStackExecution: rawFlags & 0x20000 != 0,
                            isAppExtensionSafe: rawFlags & 0x2000000 != 0,
                            encryption: encryption),
            runtime: runtime(segments: segments, dependencies: resolved, pointerSize: wide ? 8 : 4),
            loadCommands: summaries)
    }

    /// One segment and the sections inside it, both bounded by the command's own length.
    private static func segment(in body: Bytes, wide: Bool, length: Int) throws -> MachOBinary.Segment {
        let headerSize = wide ? 72 : 56
        let sectionSize = wide ? 80 : 68
        guard length >= headerSize else { throw InspectionError.malformedHeader }
        let name = try body.name(8)
        let sectionCount = Int(try body.word(wide ? 64 : 48))
        guard sectionCount <= (length - headerSize) / sectionSize else { throw InspectionError.malformedHeader }
        let sections = try (0..<sectionCount).map { index -> MachOBinary.Section in
            let base = headerSize + index * sectionSize
            return MachOBinary.Section(
                segment: try body.name(base + 16), name: try body.name(base),
                address: try body.address(base + 32, wide: wide),
                size: try body.address(base + (wide ? 40 : 36), wide: wide),
                offset: try body.word(base + (wide ? 48 : 40)),
                flags: try body.word(base + (wide ? 64 : 56)))
        }
        return MachOBinary.Segment(
            name: name,
            virtualAddress: try body.address(24, wide: wide),
            virtualSize: try body.address(wide ? 32 : 28, wide: wide),
            fileOffset: try body.address(wide ? 40 : 32, wide: wide),
            fileSize: try body.address(wide ? 48 : 36, wide: wide),
            initialProtection: try body.word(wide ? 60 : 44),
            maximumProtection: try body.word(wide ? 56 : 40),
            sections: sections)
    }

    /// Which language runtimes the file carries traces of, stated at the strength of the trace.
    ///
    /// Metadata sections and a linked runtime library prove the runtime is present. Neither
    /// proves what the source was written in, and C leaves no marker of its own at all, so the
    /// answer for it stays Unknown rather than being guessed from the absence of others.
    private static func runtime(segments: [MachOBinary.Segment], dependencies: [MachOBinary.Dependency],
                                pointerSize: Int) -> MachOBinary.Runtime {
        let all = segments.flatMap(\.sections)
        let sections = all.map(\.name)
        /// A pointer array's length divided by the pointer size is an exact count of entries.
        func entries(_ name: String, width: Int) -> Int {
            Int((all.first { $0.name == name }?.size ?? 0) / UInt64(width))
        }
        let libraries = dependencies.map(\.installName)
        var evidence: [MachOBinary.Runtime.Evidence] = []

        let swiftSections = sections.filter { $0.hasPrefix("__swift") }.sorted()
        for name in swiftSections.prefix(6) {
            evidence.append(.init(subject: "Swift", description: "\(name) section"))
        }
        let swiftLibraries = libraries.filter { $0.contains("libswift") || $0.contains("/swift/") }
        for name in swiftLibraries.prefix(3) {
            evidence.append(.init(subject: "Swift", description: "Links \((name as NSString).lastPathComponent)"))
        }

        let objcSections = sections.filter { $0.hasPrefix("__objc") }.sorted()
        for name in objcSections.prefix(6) {
            evidence.append(.init(subject: "Objective-C", description: "\(name) section"))
        }
        let objcRuntime = libraries.contains { $0.contains("libobjc") }
        if objcRuntime { evidence.append(.init(subject: "Objective-C", description: "Links libobjc")) }

        let cxx = libraries.filter { $0.contains("libc++") || $0.contains("libstdc++") }
        for name in cxx.prefix(2) {
            evidence.append(.init(subject: "C/C++", description: "Links \((name as NSString).lastPathComponent)"))
        }

        // Nothing was parsed to look in, so nothing can be said either way.
        let inspected = !segments.isEmpty || !dependencies.isEmpty
        func state(_ found: Bool) -> MachOBinary.Runtime.Detection {
            guard inspected else { return .unknown }
            return found ? .detected : .notFound
        }
        return .init(swift: state(!swiftSections.isEmpty || !swiftLibraries.isEmpty),
                     objectiveC: state(!objcSections.isEmpty || objcRuntime),
                     cFamily: cxx.isEmpty ? .unknown : .likely,
                     evidence: evidence,
                     objectiveCMetadata: .init(classes: entries("__objc_classlist", width: pointerSize),
                                               categories: entries("__objc_catlist", width: pointerSize),
                                               protocols: entries("__objc_protolist", width: pointerSize),
                                               selectorReferences: entries("__objc_selrefs", width: pointerSize)),
                     swiftMetadata: .init(types: entries("__swift5_types", width: 4),
                                          protocolConformances: entries("__swift5_proto", width: 4),
                                          protocols: entries("__swift5_protos", width: 4)))
    }

    // MARK: - Bounded reading

    /// Bounds-checked access to one region: a header, or the body of a single load command.
    ///
    /// Every accessor proves its own range before it reads, so a caller cannot read past the
    /// region by getting an offset wrong, and a field that runs off the end is an error rather
    /// than a crash or a neighbouring command's bytes.
    private struct Bytes {
        private let data: Data
        private let little: Bool

        init(_ data: Data, little: Bool) {
            self.data = Data(data)
            self.little = little
        }

        var count: Int { data.count }

        func word(_ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset <= data.count - 4 else { throw InspectionError.malformedHeader }
            return (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[offset + $1]) << ((little ? $1 : 3 - $1) * 8) }
        }

        func quad(_ offset: Int) throws -> UInt64 {
            let first = UInt64(try word(offset))
            let second = UInt64(try word(offset + 4))
            return little ? first | second << 32 : first << 32 | second
        }

        /// A field that is eight bytes in a 64-bit command and four in its 32-bit twin.
        func address(_ offset: Int, wide: Bool) throws -> UInt64 {
            wide ? try quad(offset) : UInt64(try word(offset))
        }

        /// A NUL-terminated string a command points at, which must lie inside that command.
        func string(from offset: Int) throws -> String {
            guard offset >= 8, offset < data.count else { throw InspectionError.malformedHeader }
            let end = data[offset...].firstIndex(of: 0) ?? data.endIndex
            guard let text = String(data: data[offset..<end], encoding: .utf8) else { throw InspectionError.malformedHeader }
            return text
        }

        /// A fixed-width name field, which the format does not require to be NUL-terminated.
        func name(_ offset: Int, length: Int = 16) throws -> String {
            guard offset >= 0, offset + length <= data.count else { throw InspectionError.malformedHeader }
            return String(decoding: data[offset..<(offset + length)].prefix { $0 != 0 }, as: UTF8.self)
        }

        func uuid(_ offset: Int) throws -> String {
            guard offset >= 0, offset + 16 <= data.count else { throw InspectionError.malformedHeader }
            let bytes = Array(data[offset..<(offset + 16)])
            let groups = [0..<4, 4..<6, 6..<8, 8..<10, 10..<16]
            return groups.map { range in bytes[range].map { String(format: "%02X", $0) }.joined() }.joined(separator: "-")
        }
    }

    // MARK: - Names and versions

    private static let dependencyKinds: [UInt32: MachOBinary.Dependency.Kind] = [
        0xc: .required, 0x80000018: .weak, 0x8000001f: .reExported, 0x20: .lazy, 0x80000023: .upward,
    ]

    private static let platforms: [UInt32: String] = [
        1: "macOS", 2: "iOS", 3: "tvOS", 4: "watchOS", 5: "bridgeOS", 6: "Mac Catalyst",
        7: "iOS Simulator", 8: "tvOS Simulator", 9: "watchOS Simulator", 10: "DriverKit", 11: "visionOS",
    ]

    private static let toolNames: [UInt32: String] = [1: "Clang", 2: "Swift", 3: "ld", 4: "lld"]

    private static let commandNames: [UInt32: String] = [
        0x1: "LC_SEGMENT", 0x2: "LC_SYMTAB", 0x3: "LC_SYMSEG", 0x4: "LC_THREAD", 0x5: "LC_UNIXTHREAD",
        0xb: "LC_DYSYMTAB", 0xc: "LC_LOAD_DYLIB", 0xd: "LC_ID_DYLIB", 0xe: "LC_LOAD_DYLINKER",
        0xf: "LC_ID_DYLINKER", 0x10: "LC_PREBOUND_DYLIB", 0x11: "LC_ROUTINES", 0x12: "LC_SUB_FRAMEWORK",
        0x13: "LC_SUB_UMBRELLA", 0x14: "LC_SUB_CLIENT", 0x15: "LC_SUB_LIBRARY", 0x16: "LC_TWOLEVEL_HINTS",
        0x17: "LC_PREBIND_CKSUM", 0x80000018: "LC_LOAD_WEAK_DYLIB", 0x19: "LC_SEGMENT_64",
        0x1a: "LC_ROUTINES_64", 0x1b: "LC_UUID", 0x8000001c: "LC_RPATH", 0x1d: "LC_CODE_SIGNATURE",
        0x1e: "LC_SEGMENT_SPLIT_INFO", 0x8000001f: "LC_REEXPORT_DYLIB", 0x20: "LC_LAZY_LOAD_DYLIB",
        0x21: "LC_ENCRYPTION_INFO", 0x22: "LC_DYLD_INFO", 0x80000022: "LC_DYLD_INFO_ONLY",
        0x80000023: "LC_LOAD_UPWARD_DYLIB", 0x24: "LC_VERSION_MIN_MACOSX", 0x25: "LC_VERSION_MIN_IPHONEOS",
        0x26: "LC_FUNCTION_STARTS", 0x27: "LC_DYLD_ENVIRONMENT", 0x80000028: "LC_MAIN",
        0x29: "LC_DATA_IN_CODE", 0x2a: "LC_SOURCE_VERSION", 0x2b: "LC_DYLIB_CODE_SIGN_DRS",
        0x2c: "LC_ENCRYPTION_INFO_64", 0x2d: "LC_LINKER_OPTION", 0x2e: "LC_LINKER_OPTIMIZATION_HINT",
        0x2f: "LC_VERSION_MIN_TVOS", 0x30: "LC_VERSION_MIN_WATCHOS", 0x31: "LC_NOTE",
        0x32: "LC_BUILD_VERSION", 0x80000033: "LC_DYLD_EXPORTS_TRIE", 0x80000034: "LC_DYLD_CHAINED_FIXUPS",
        0x80000035: "LC_FILESET_ENTRY", 0x36: "LC_ATOM_INFO",
    ]

    /// Header flags worth showing, each with what it means for the reader.
    private static let flagTable: [(bit: UInt32, name: String, explanation: String)] = [
        (0x1, "NOUNDEFS", "No undefined references remain"),
        (0x4, "DYLDLINK", "Uses the dynamic linker"),
        (0x8, "BINDATLOAD", "Bindings are resolved when the file is loaded"),
        (0x20, "SPLIT_SEGS", "Read-only and writable segments are kept apart"),
        (0x80, "TWOLEVEL", "Two-level namespace: each symbol records the library it came from"),
        (0x100, "FORCE_FLAT", "Forces the flat symbol namespace"),
        (0x2000, "SUBSECTIONS_VIA_SYMBOLS", "Unused code can be dropped at symbol boundaries"),
        (0x8000, "WEAK_DEFINES", "Defines weak symbols"),
        (0x10000, "BINDS_TO_WEAK", "Binds to weak symbols in other libraries"),
        (0x20000, "ALLOW_STACK_EXECUTION", "The stack is executable"),
        (0x80000, "SETUID_SAFE", "Declared safe to run with elevated privileges"),
        (0x100000, "NO_REEXPORTED_DYLIBS", "Re-exports no other library"),
        (0x200000, "PIE", "Position independent: loads at a randomised address"),
        (0x400000, "DEAD_STRIPPABLE_DYLIB", "May be dropped when nothing uses it"),
        (0x800000, "HAS_TLV_DESCRIPTORS", "Uses thread-local variables"),
        (0x1000000, "NO_HEAP_EXECUTION", "The heap is not executable"),
        (0x2000000, "APP_EXTENSION_SAFE", "Uses only API allowed in app extensions"),
        (0x80000000, "DYLIB_IN_CACHE", "Part of the dyld shared cache"),
    ]

    private static func flags(_ value: UInt32) -> [MachOBinary.Flag] {
        flagTable.filter { value & $0.bit != 0 }.map { .init(name: $0.name, explanation: $0.explanation) }
    }

    private static func isFat(_ magic: UInt32) -> Bool {
        [0xcafebabe, 0xbebafeca, 0xcafebabf, 0xbfbafeca].contains(magic)
    }

    /// The magic as the file itself reads it. A little-endian file holds `cf fa ed fe`, which is
    /// `MH_MAGIC_64` in its own byte order; calling that `MH_CIGAM_64` would report the reader's
    /// endianness rather than the file's, which is the opposite of what the constant means.
    private static func magicName(wide: Bool) -> String {
        wide ? "MH_MAGIC_64" : "MH_MAGIC"
    }

    private static func cpuTypeName(_ cpu: UInt32) -> String {
        switch cpu {
        case 0x0100000c: "ARM64"
        case 0xc: "ARM"
        case 0x01000007: "X86_64"
        case 7: "X86"
        case 18: "POWERPC"
        case 0x01000012: "POWERPC64"
        default: String(format: "0x%08x", cpu)
        }
    }

    private static func cpuSubtypeName(_ cpu: UInt32, _ subtype: UInt32) -> String {
        switch (cpu, subtype & 0x00ffffff) {
        case (0x0100000c, 0): "ARM64_ALL"
        case (0x0100000c, 1): "ARM64_V8"
        case (0x0100000c, 2): "ARM64E"
        case (0x01000007, 3): "X86_64_ALL"
        case (0x01000007, 8): "X86_64_H"
        case (7, 3): "X86_ALL"
        default: String(format: "0x%08x", subtype)
        }
    }

    /// `xxxx.yy.zz`, with a zero patch left off, which is how these versions are normally written.
    private static func version(_ value: UInt32) -> String {
        let patch = value & 0xff
        return patch == 0 ? "\(value >> 16).\((value >> 8) & 0xff)" : "\(value >> 16).\((value >> 8) & 0xff).\(patch)"
    }

    /// `LC_SOURCE_VERSION` packs five fields into 64 bits; trailing zeroes carry no information.
    private static func sourceVersionText(_ value: UInt64) -> String {
        var parts = [value >> 40, (value >> 30) & 0x3ff, (value >> 20) & 0x3ff, (value >> 10) & 0x3ff, value & 0x3ff]
        while parts.count > 2, parts.last == 0 { parts.removeLast() }
        return parts.map(String.init).joined(separator: ".")
    }

    private static func thin(_ data: Data) throws -> String? {
        guard data.count >= 4 else { return nil }
        let magic = word(data, 0, little: false)
        guard [0xfeedface, 0xcefaedfe, 0xfeedfacf, 0xcffaedfe].contains(magic) else { return nil }
        let wide = magic == 0xfeedfacf || magic == 0xcffaedfe
        guard data.count >= (wide ? 32 : 28) else { throw InspectionError.malformedHeader }
        let little = magic == 0xcefaedfe || magic == 0xcffaedfe
        return name(word(data, 4, little: little), word(data, 8, little: little))
    }

    private static func word(_ data: Data, _ offset: Int, little: Bool) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << ((little ? $1 : 3 - $1) * 8) }
    }

    private static func integer(_ data: Data, _ offset: Int, wide: Bool, little: Bool) -> UInt64 {
        guard wide else { return UInt64(word(data, offset, little: little)) }
        let first = UInt64(word(data, offset, little: little))
        let second = UInt64(word(data, offset + 4, little: little))
        return little ? first | second << 32 : first << 32 | second
    }

    private static func name(_ cpu: UInt32, _ subtype: UInt32) -> String {
        switch cpu {
        case 0x0100000c: return subtype & 0x00ffffff == 2 ? "arm64e" : "arm64"
        case 0x01000007: return subtype & 0x00ffffff == 8 ? "x86_64h" : "x86_64"
        case 7: return "i386"
        case 12: return "arm"
        case 18: return "ppc"
        case 0x01000012: return "ppc64"
        default: return String(format: "CPU 0x%08x", cpu)
        }
    }
}
