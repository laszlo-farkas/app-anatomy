import Foundation

/// Builds Mach-O files a byte at a time.
///
/// The parser has to be right about files this Mac does not happen to have installed — 32-bit
/// slices, big-endian headers, the pre-2018 version command, a bundle, a truncated file — and it
/// has to stay right when a structure is deliberately wrong. Fixtures make those cases ordinary
/// test input instead of something to go looking for on disk.
struct MachOFixture {
    var cpu: UInt32 = 0x0100000c
    var subtype: UInt32 = 0
    var fileType: UInt32 = 2
    /// NOUNDEFS | DYLDLINK | TWOLEVEL | PIE, which is what a normal executable carries.
    var flags: UInt32 = 0x00200085
    var commands: [Data] = []
    /// Symbols to lay out after the load commands, with `LC_SYMTAB` pointed at them.
    var symbols: [(name: String, type: UInt8, value: UInt64)] = []

    mutating func add(_ command: Data) { commands.append(command) }

    func data() -> Data {
        var commandList = commands
        var trailing = Data()
        if !symbols.isEmpty {
            // The tables sit after the commands, so their offsets depend on the command that
            // points at them — which is why this is computed here rather than by the caller.
            let headerSize = 32
            let symbolTableSize = 24
            let commandBytes = commands.reduce(0) { $0 + $1.count } + symbolTableSize
            let symbolOffset = headerSize + commandBytes
            var entries = Data()
            var strings = Data([0])
            for symbol in symbols {
                entries.append(MachOFixture.words([UInt32(strings.count)]))
                entries.append(Data([symbol.type, 1, 0, 0]))
                entries.append(MachOFixture.quad(symbol.value))
                strings.append(Data(symbol.name.utf8))
                strings.append(0)
            }
            commandList.append(MachOFixture.words([0x2, UInt32(symbolTableSize), UInt32(symbolOffset),
                                                   UInt32(symbols.count), UInt32(symbolOffset + entries.count),
                                                   UInt32(strings.count)]))
            trailing = entries + strings
        }
        let body = commandList.reduce(Data(), +)
        var file = MachOFixture.words([0xfeedfacf, cpu, subtype, fileType, UInt32(commandList.count), UInt32(body.count), flags, 0])
        file.append(body)
        file.append(trailing)
        return file
    }

    // MARK: - Load commands

    static func dylib(_ path: String, command: UInt32 = 0xc, current: UInt32 = 0x00010000, compatibility: UInt32 = 0x00010000) -> Data {
        payload(command: command, fixed: words([24, 0, current, compatibility]), text: path, textOffset: 24)
    }

    static func rpath(_ path: String) -> Data {
        payload(command: 0x8000001c, fixed: words([12]), text: path, textOffset: 12)
    }

    static func dylinker(_ path: String) -> Data {
        payload(command: 0xe, fixed: words([12]), text: path, textOffset: 12)
    }

    static func buildVersion(platform: UInt32 = 1, minimum: UInt32, sdk: UInt32, tools: [(UInt32, UInt32)] = []) -> Data {
        var command = words([0x32, UInt32(24 + tools.count * 8), platform, minimum, sdk, UInt32(tools.count)])
        for tool in tools { command.append(words([tool.0, tool.1])) }
        return command
    }

    static func versionMin(command: UInt32 = 0x24, minimum: UInt32, sdk: UInt32) -> Data {
        words([command, 16, minimum, sdk])
    }

    static func uuid(_ bytes: [UInt8]) -> Data {
        var command = words([0x1b, 24])
        command.append(contentsOf: bytes)
        return command
    }

    static func sourceVersion(_ value: UInt64) -> Data {
        words([0x2a, 16]) + quad(value)
    }

    static func codeSignature(offset: UInt32, size: UInt32) -> Data {
        words([0x1d, 16, offset, size])
    }

    /// The 64-bit encryption command; the 32-bit one is 20 bytes and cannot appear here.
    static func encryption(id: UInt32) -> Data {
        words([0x2c, 24, 0, 0, id, 0])
    }

    static func symtab(symbols: UInt32) -> Data {
        words([0x2, 24, 0, symbols, 0, 0])
    }

    static func dysymtab(local: UInt32, defined: UInt32, undefined: UInt32) -> Data {
        var command = words([0xb, 80, 0, local, local, defined, local + defined, undefined])
        command.append(Data(repeating: 0, count: 80 - 32))
        return command
    }

    static func mainCommand(entry: UInt64 = 0x4000) -> Data {
        words([0x80000028, 24]) + quad(entry) + quad(0)
    }

    /// An unrecognised command, which must be reported rather than treated as a failure.
    static func unknown(command: UInt32 = 0x7fff0001, bytes: Int = 16) -> Data {
        words([command, UInt32(bytes)]) + Data(repeating: 0, count: bytes - 8)
    }

    static func segment(_ name: String, virtualSize: UInt64 = 0x4000, fileOffset: UInt64 = 0,
                        fileSize: UInt64 = 0x4000, protection: UInt32 = 5,
                        sections: [String] = []) -> Data {
        var command = words([0x19, UInt32(72 + sections.count * 80)])
        command.append(name16(name))
        command.append(quad(0x100000000) + quad(virtualSize) + quad(fileOffset) + quad(fileSize))
        command.append(words([protection, protection, UInt32(sections.count), 0]))
        for (index, section) in sections.enumerated() {
            command.append(name16(section))
            command.append(name16(name))
            command.append(quad(UInt64(0x100000000 + index * 0x100)) + quad(0x100))
            command.append(words([UInt32(0x1000 + index * 0x100), 4, 0, 0, 0, 0, 0, 0]))
        }
        return command
    }

    // MARK: - Files

    /// A universal file, laid out the way the linker lays one out.
    static func universal(_ slices: [(cpu: UInt32, subtype: UInt32, data: Data)]) -> Data {
        let alignment = 0x4000
        var offsets: [Int] = []
        var cursor = (8 + slices.count * 20 + alignment - 1) / alignment * alignment
        for slice in slices {
            offsets.append(cursor)
            cursor = (cursor + slice.data.count + alignment - 1) / alignment * alignment
        }
        var header = bigWords([0xcafebabe, UInt32(slices.count)])
        for (index, slice) in slices.enumerated() {
            header.append(bigWords([slice.cpu, slice.subtype, UInt32(offsets[index]), UInt32(slice.data.count), 14]))
        }
        var file = header
        for (index, slice) in slices.enumerated() {
            file.append(Data(repeating: 0, count: offsets[index] - file.count))
            file.append(slice.data)
        }
        return file
    }

    // MARK: - Bytes

    static func words(_ values: [UInt32]) -> Data {
        Data(values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } })
    }

    static func bigWords(_ values: [UInt32]) -> Data {
        Data(values.flatMap { value in (0..<4).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } })
    }

    static func quad(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    /// A fixed sixteen-byte name field, truncated rather than overflowing like the format does.
    static func name16(_ text: String) -> Data {
        var bytes = Data(text.utf8.prefix(16))
        bytes.append(Data(repeating: 0, count: 16 - bytes.count))
        return bytes
    }

    /// A command whose trailing string is addressed by an offset, padded to eight bytes.
    private static func payload(command: UInt32, fixed: Data, text: String, textOffset: Int) -> Data {
        let bytes = Data(text.utf8) + Data([0])
        let size = (textOffset + bytes.count + 7) / 8 * 8
        var result = words([command, UInt32(size)]) + fixed + bytes
        result.append(Data(repeating: 0, count: size - result.count))
        return result
    }
}

extension MachOFixture {
    /// Writes a fixture to a temporary file and hands back the URL and a way to remove it.
    static func write(_ data: Data, named name: String = UUID().uuidString) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }
}
