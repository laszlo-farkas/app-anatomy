import Foundation

/// The names in a binary's symbol table, read only when someone asks for them.
///
/// The counts in the header are cheap and always shown; the names are not. A framework can
/// carry 150,000 of them and megabytes of string data, which is worth reading when a reader
/// opens the Symbols list and worth skipping in every other case. Nothing here is executed or
/// demangled: these are the names as the linker left them.
struct MachOSymbolTable: Sendable, Equatable {
    struct Symbol: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable, CaseIterable {
            case exported = "Exported"
            case defined = "Defined"
            case undefined = "Undefined"
            case indirect = "Re-exported"
            case absolute = "Absolute"
            case debug = "Debug"

            /// Undefined symbols are what the binary imports from elsewhere.
            var isImport: Bool { self == .undefined }
        }

        let name: String
        let kind: Kind
        let address: UInt64
        var id: String { "\(kind.rawValue)\u{1}\(name)\u{1}\(address)" }
    }

    let architecture: String
    let symbols: [Symbol]
    let exportedCount: Int
    let importedCount: Int
    let localCount: Int
    let debugCount: Int
    let totalCount: Int
    /// True when more names exist than were read, so the list never implies it is complete.
    let isTruncated: Bool

    var isEmpty: Bool { totalCount == 0 }

    /// Release builds normally ship with no local names and no debug entries. Neither is a fault.
    var isStripped: Bool { localCount == 0 }
    var hasDebugSymbols: Bool { debugCount > 0 }

    func filtered(_ query: String, kind: Symbol.Kind?) -> [Symbol] {
        symbols.filter { symbol in
            (kind == nil || symbol.kind == kind)
                && (query.isEmpty || symbol.name.localizedCaseInsensitiveContains(query))
        }
    }
}

extension MachOInspector {
    /// Reads the symbol names for one slice.
    ///
    /// Both tables are bounded against the file before a byte is read, and the string table is
    /// read once rather than seeking per symbol — 150,000 seeks would take seconds where one
    /// bounded read takes milliseconds. Names are collected up to `limit`; the counts are
    /// exact regardless, because every entry is classified even when its name is not kept.
    static func symbols(at url: URL, slice: MachOBinary.Slice,
                        limit: Int = 100_000, maximumStringBytes: Int = 64 * 1024 * 1024) throws -> MachOSymbolTable {
        guard let table = slice.symbolTable, table.symbolCount > 0 else {
            return MachOSymbolTable(architecture: slice.architecture, symbols: [], exportedCount: 0,
                                    importedCount: 0, localCount: 0, debugCount: 0, totalCount: 0,
                                    isTruncated: false)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        let entrySize = slice.header.is64Bit ? 16 : 12
        let symbolStart = slice.offset + UInt64(table.symbolOffset)
        let stringStart = slice.offset + UInt64(table.stringOffset)
        let count = Int(table.symbolCount)
        guard symbolStart <= length, stringStart <= length,
              UInt64(count) <= (length - symbolStart) / UInt64(entrySize),
              UInt64(table.stringSize) <= length - stringStart,
              Int(table.stringSize) <= maximumStringBytes
        else { throw InspectionError.malformedHeader }

        try handle.seek(toOffset: stringStart)
        let strings = try handle.read(upToCount: Int(table.stringSize)) ?? Data()
        guard strings.count == Int(table.stringSize) else { throw InspectionError.malformedHeader }
        try handle.seek(toOffset: symbolStart)
        let entries = try handle.read(upToCount: count * entrySize) ?? Data()
        guard entries.count == count * entrySize else { throw InspectionError.malformedHeader }

        let little = slice.header.isLittleEndian
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) { $0 | UInt32(entries[offset + $1]) << ((little ? $1 : 3 - $1) * 8) }
        }
        func value(_ offset: Int) -> UInt64 {
            guard slice.header.is64Bit else { return UInt64(word(offset)) }
            let first = UInt64(word(offset)), second = UInt64(word(offset + 4))
            return little ? first | second << 32 : first << 32 | second
        }
        /// A name is whatever lies between its offset and the next NUL inside the string table.
        func name(at offset: UInt32) -> String? {
            let start = Int(offset)
            guard start > 0, start < strings.count else { return nil }
            let end = strings[start...].firstIndex(of: 0) ?? strings.endIndex
            guard end > start else { return nil }
            return String(data: strings[start..<end], encoding: .utf8)
        }

        var symbols: [MachOSymbolTable.Symbol] = []
        symbols.reserveCapacity(min(count, limit))
        var exported = 0, imported = 0, local = 0, debug = 0
        for index in 0..<count {
            if index % 4096 == 0 { try Task.checkCancellation() }
            let base = index * entrySize
            let type = entries[base + 4]
            let kind: MachOSymbolTable.Symbol.Kind
            if type & 0xe0 != 0 {
                kind = .debug
                debug += 1
            } else {
                let isExternal = type & 0x01 != 0
                switch type & 0x0e {
                case 0x0: kind = .undefined
                case 0x2: kind = .absolute
                case 0xa: kind = .indirect
                default: kind = isExternal ? .exported : .defined
                }
                if kind == .undefined { imported += 1 }
                else if isExternal { exported += 1 }
                else { local += 1 }
            }
            guard symbols.count < limit, let text = name(at: word(base)) else { continue }
            symbols.append(.init(name: text, kind: kind, address: value(base + 8)))
        }
        return MachOSymbolTable(architecture: slice.architecture,
                                symbols: symbols.sorted { $0.name < $1.name },
                                exportedCount: exported, importedCount: imported, localCount: local,
                                debugCount: debug, totalCount: count, isTruncated: count > limit)
    }
}
