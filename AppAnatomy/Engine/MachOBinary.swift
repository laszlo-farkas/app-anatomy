import Foundation

/// What a Mach-O file declares about itself, read from its header and load commands.
///
/// Every value here is a declaration found in the file. Nothing is mapped, loaded or executed,
/// and nothing is inferred past the bytes: where the file does not answer a question the value is
/// absent, so the interface can say "not declared" instead of inventing a default.
///
/// A universal file keeps one `Slice` per architecture rather than one merged answer, because the
/// answers genuinely differ between them. An Intel slice can carry a different minimum OS, a
/// different dependency list and different sections from the arm64 slice beside it.
struct MachOBinary: Sendable, Equatable, Codable {

    /// The declared file type, kept as its raw value so an unfamiliar one is reported, not lost.
    struct FileType: Sendable, Equatable, Codable {
        let value: UInt32
        private static let known: [UInt32: (String, String)] = [
            1: ("Object File", "MH_OBJECT"), 2: ("Executable", "MH_EXECUTE"),
            3: ("Fixed VM Library", "MH_FVMLIB"), 4: ("Core Dump", "MH_CORE"),
            5: ("Preloaded Executable", "MH_PRELOAD"), 6: ("Dynamic Library", "MH_DYLIB"),
            7: ("Dynamic Linker", "MH_DYLINKER"), 8: ("Bundle", "MH_BUNDLE"),
            9: ("Dynamic Library Stub", "MH_DYLIB_STUB"), 10: ("Debug Symbols", "MH_DSYM"),
            11: ("Kernel Extension", "MH_KEXT_BUNDLE"), 12: ("File Set", "MH_FILESET"),
        ]
        var title: String { Self.known[value]?.0 ?? "Unrecognised Type" }
        var constant: String { Self.known[value]?.1 ?? String(format: "0x%08x", value) }
    }

    /// A header flag with what it means, so the advanced view explains rather than abbreviates.
    struct Flag: Sendable, Equatable, Codable, Identifiable {
        let name: String
        let explanation: String
        var id: String { name }
        var constant: String { "MH_" + name }
    }

    struct Header: Sendable, Equatable, Codable {
        let magic: String
        let is64Bit: Bool
        let isLittleEndian: Bool
        let cpuType: UInt32
        let cpuSubtype: UInt32
        let cpuTypeName: String
        let cpuSubtypeName: String
        let fileType: FileType
        let loadCommandCount: Int
        let loadCommandBytes: Int
        let rawFlags: UInt32
        let flags: [Flag]
    }

    struct Dependency: Sendable, Equatable, Codable, Identifiable {
        enum Kind: String, Sendable, Codable {
            case required = "Required", weak = "Weak", reExported = "Re-exported"
            case lazy = "Lazy", upward = "Upward"
        }

        enum Classification: String, Sendable, Codable {
            case systemFramework = "Apple System Framework"
            case privateFramework = "Apple Private Framework"
            case systemLibrary = "Apple System Library"
            case embeddedFramework = "Embedded Framework"
            case embeddedLibrary = "Embedded Library"
            case external = "External Dependency"
            case unresolved = "Unresolved Dependency"

            /// The heading this classification is listed under.
            var group: String {
                switch self {
                case .systemFramework: "System Frameworks"
                case .privateFramework: "Apple Private Frameworks"
                case .systemLibrary: "System Libraries"
                case .embeddedFramework: "Embedded Frameworks"
                case .embeddedLibrary: "Embedded Libraries"
                case .external: "External Dependencies"
                case .unresolved: "Unresolved"
                }
            }

            /// Presentation order: what the application ships comes before what macOS provides.
            static let ordered: [Classification] = [
                .embeddedFramework, .embeddedLibrary, .external, .unresolved,
                .systemFramework, .privateFramework, .systemLibrary,
            ]
        }

        let installName: String
        let kind: Kind
        let currentVersion: String
        let compatibilityVersion: String
        let classification: Classification
        /// Where the install name leads on this disk, when it leads anywhere.
        let resolvedPath: String?
        /// How the install name was followed, step by step, so the answer can be checked.
        let resolution: [String]

        var id: String { "\(kind.rawValue)\u{1}\(installName)" }
        var isWeak: Bool { kind == .weak }

        /// The name worth reading: a framework is named by its bundle, a library by its file.
        var name: String {
            let components = installName.split(separator: "/").map(String.init)
            return components.first { $0.hasSuffix(".framework") } ?? components.last ?? installName
        }
    }

    /// An `LC_RPATH` entry: where dyld looks when an install name begins with `@rpath`.
    struct RuntimeSearchPath: Sendable, Equatable, Codable, Identifiable {
        let path: String
        let expanded: String?
        let exists: Bool
        var id: String { path }
    }

    struct Section: Sendable, Equatable, Codable, Identifiable {
        let segment: String
        let name: String
        let address: UInt64
        let size: UInt64
        let offset: UInt32
        let flags: UInt32
        var id: String { "\(segment),\(name)" }
    }

    struct Segment: Sendable, Equatable, Codable, Identifiable {
        let name: String
        let virtualAddress: UInt64
        let virtualSize: UInt64
        let fileOffset: UInt64
        let fileSize: UInt64
        let initialProtection: UInt32
        let maximumProtection: UInt32
        let sections: [Section]

        var id: String { "\(name)\u{1}\(fileOffset)" }

        /// Reads as the loader sees it: what the pages are allowed to do once mapped.
        var protection: String {
            let parts = [(1, "Read"), (2, "Write"), (4, "Execute")]
                .filter { initialProtection & UInt32($0.0) != 0 }.map(\.1)
            return parts.isEmpty ? "None" : parts.joined(separator: " + ")
        }
    }

    struct BuildInfo: Sendable, Equatable, Codable {
        let platform: String?
        let minimumOS: String?
        let sdk: String?
        let sourceVersion: String?
        let uuid: String?
        let tools: [String]
        /// The load command these values came from, because the older one carries less.
        let source: String?
    }

    struct SecurityProperties: Sendable, Equatable, Codable {
        let hasCodeSignature: Bool
        let codeSignatureBytes: UInt64?
        let isPositionIndependent: Bool
        let allowsStackExecution: Bool
        let isAppExtensionSafe: Bool
        /// Only `LC_ENCRYPTION_INFO` can answer this; its absence is not a "no".
        let encryption: EvidenceState
    }

    /// Which language runtimes the file shows traces of, and what those traces are.
    ///
    /// Sections and dependencies prove a runtime is linked in. They do not prove which language
    /// the source was written in, so the wording stays at what the evidence supports.
    struct Runtime: Sendable, Equatable, Codable {
        enum Detection: String, Sendable, Codable {
            case detected = "Detected", likely = "Likely", notFound = "Not found", unknown = "Unknown"
        }

        struct Evidence: Sendable, Equatable, Identifiable, Codable {
            let subject: String
            let description: String
            var id: String { subject + "\u{1}" + description }
        }

        let swift: Detection
        let objectiveC: Detection
        let cFamily: Detection
        let evidence: [Evidence]
        let objectiveCMetadata: ObjectiveCMetadata
        let swiftMetadata: SwiftMetadata
    }

    /// Counts from the symbol tables. The names themselves are not read here.
    struct Symbols: Sendable, Equatable, Codable {
        let total: Int
        let localCount: Int
        let definedExternalCount: Int
        let undefinedCount: Int
        /// Release builds normally ship without local symbol names. That is not a fault.
        var hasLocalSymbols: Bool { localCount > 0 }
    }

    /// Where the names live, for the pass that reads them on request.
    ///
    /// Offsets are relative to the start of the slice, not the file, which is what makes them
    /// usable in a universal binary where the slice does not begin at zero.
    struct SymbolTableLocation: Sendable, Equatable, Codable {
        let symbolOffset: UInt32
        let symbolCount: UInt32
        let stringOffset: UInt32
        let stringSize: UInt32
    }

    /// How much Objective-C metadata the binary carries, counted from the sections that hold it.
    ///
    /// These sections are arrays of pointers, so their length divided by the pointer size is an
    /// exact count of entries. It is not a class dump: no name is read and no class is described.
    struct ObjectiveCMetadata: Sendable, Equatable, Codable {
        let classes: Int
        let categories: Int
        let protocols: Int
        let selectorReferences: Int
        var isEmpty: Bool { classes == 0 && categories == 0 && protocols == 0 && selectorReferences == 0 }
    }

    /// The same counting for Swift's metadata sections, which hold 4-byte relative pointers.
    struct SwiftMetadata: Sendable, Equatable, Codable {
        let types: Int
        let protocolConformances: Int
        let protocols: Int
        var isEmpty: Bool { types == 0 && protocolConformances == 0 && protocols == 0 }
    }

    /// One line of the size breakdown: what a part of the file is, and how much of it there is.
    struct SizeComponent: Sendable, Equatable, Identifiable, Codable {
        let name: String
        let bytes: UInt64
        let detail: String?
        var id: String { name }
    }

    struct LoadCommand: Sendable, Equatable, Codable, Identifiable {
        let index: Int
        let name: String
        let value: UInt32
        let bytes: Int
        let detail: String?
        var id: Int { index }
    }

    struct Slice: Sendable, Equatable, Codable, Identifiable {
        let architecture: String
        let offset: UInt64
        let size: UInt64
        let header: Header
        let build: BuildInfo
        /// An `LC_ID_DYLIB` install name: what this library calls itself to everyone linking it.
        let identifier: String?
        let dependencies: [Dependency]
        let runtimeSearchPaths: [RuntimeSearchPath]
        let dynamicLinker: String?
        let segments: [Segment]
        let symbols: Symbols?
        let symbolTable: SymbolTableLocation?
        let security: SecurityProperties
        let runtime: Runtime
        let loadCommands: [LoadCommand]

        var id: String { "\(architecture)\u{1}\(offset)" }
        var platform: String? { build.platform }
        var minimumOS: String? { build.minimumOS }
        var sdk: String? { build.sdk }

        /// Bytes the segments account for, against the bytes the slice occupies.
        var unaccountedBytes: UInt64 {
            let covered = segments.reduce(0) { $0 + $1.fileSize }
            return covered < size ? size - covered : 0
        }

        /// What the slice's bytes are spent on, largest first.
        ///
        /// This is the honest answer to "why is this binary this big": every segment's own file
        /// bytes, plus whatever lies outside any segment, which is where the code signature and
        /// the fat file's padding end up.
        var sizeBreakdown: [SizeComponent] {
            var components = segments
                .filter { $0.fileSize > 0 }
                .map { SizeComponent(name: $0.name, bytes: $0.fileSize, detail: $0.protection) }
                .sorted { $0.bytes > $1.bytes }
            if unaccountedBytes > 0 {
                components.append(SizeComponent(name: "Outside any segment", bytes: unaccountedBytes,
                                                detail: security.hasCodeSignature ? "Includes the code signature" : nil))
            }
            return components
        }

        /// The sections taking the most room, which is where an unexpectedly large binary is
        /// usually explained: a big `__text`, a big `__cstring`, or megabytes of Swift metadata.
        func largestSections(limit: Int = 8) -> [Section] {
            segments.flatMap(\.sections).sorted { $0.size > $1.size }.prefix(limit).map { $0 }
        }

        var pointerSize: Int { header.is64Bit ? 8 : 4 }
    }

    /// How the shipped architectures answer the question a user actually has: will it run here.
    enum ArchitectureSupport: String, Sendable, Equatable, Codable {
        case universal, appleSilicon, intel, other, none

        /// The one question a reader actually has: will this run on the Mac in front of them.

        var title: String {
            switch self {
            case .universal: "Universal Binary"
            case .appleSilicon: "Apple Silicon only"
            case .intel: "Intel only"
            case .other: "Unrecognised architecture"
            case .none: "No Mach-O architecture"
            }
        }

        var note: String? {
            switch self {
            case .universal: "Runs natively on both Apple Silicon and Intel Macs."
            case .appleSilicon: "Runs natively on Apple Silicon Macs. Intel Macs cannot run it."
            case .intel: "Requires Rosetta 2 on Apple Silicon Macs."
            case .other, .none: nil
            }
        }
    }

    let url: URL
    let fileSize: Int64
    let isUniversal: Bool
    let slices: [Slice]

    var architectures: [String] { slices.map(\.architecture) }

    /// The slice this Mac would run, when it ships one; otherwise the first.
    var primarySlice: Slice? {
        #if arch(arm64)
        let preferred = ["arm64e", "arm64", "x86_64"]
        #else
        let preferred = ["x86_64h", "x86_64", "arm64"]
        #endif
        return preferred.lazy.compactMap { name in slices.first { $0.architecture == name } }.first ?? slices.first
    }

    var support: ArchitectureSupport {
        let silicon = architectures.contains { $0.hasPrefix("arm64") }
        let intel = architectures.contains { $0.hasPrefix("x86_64") || $0 == "i386" }
        switch (silicon, intel) {
        case (true, true): return .universal
        case (true, false): return .appleSilicon
        case (false, true): return .intel
        case (false, false): return slices.isEmpty ? .none : .other
        }
    }
}
