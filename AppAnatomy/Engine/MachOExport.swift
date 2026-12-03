import Foundation

/// The analysis as text, for a bug report, a commit message or a build pipeline.
///
/// JSON carries the model as it stands, so a script can read the same values the interface
/// shows. Markdown is for a person: the same facts in the order the interface presents them,
/// without the interface. Neither invents anything the analysis did not establish.
enum MachOExport {
    static func json(_ binary: MachOBinary) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(binary), as: UTF8.self)
    }

    /// A few lines someone can paste into a message without reformatting them.
    static func summary(_ binary: MachOBinary, name: String) -> String {
        var lines = ["\(name) — \(binary.primarySlice.map { "Mach-O \($0.header.fileType.title)" } ?? "Mach-O")"]
        lines.append("Architecture: \(binary.support.title) (\(binary.architectures.joined(separator: ", ")))")
        lines.append("File size: \(FileSize.string(binary.fileSize))")
        if let slice = binary.primarySlice {
            lines.append("Minimum \(slice.platform ?? "OS"): \(slice.minimumOS ?? "not declared"), SDK \(slice.sdk ?? "not declared")")
            lines.append("Linked libraries: \(slice.dependencies.count)")
            for classification in MachOBinary.Dependency.Classification.ordered {
                let count = slice.dependencies.count { $0.classification == classification }
                if count > 0 { lines.append("  \(classification.group): \(count)") }
            }
            lines.append("Swift: \(slice.runtime.swift.rawValue), Objective-C: \(slice.runtime.objectiveC.rawValue)")
            lines.append("Code signature: \(slice.security.hasCodeSignature ? "present" : "absent"), PIE: \(slice.security.isPositionIndependent ? "enabled" : "disabled")")
            if let uuid = slice.build.uuid { lines.append("UUID: \(uuid)") }
        }
        return lines.joined(separator: "\n")
    }

    /// The structural values as they stand in the file, for a reader who wants the raw form.
    ///
    /// This is the secondary view, not the point of the feature: it exists so nothing is hidden,
    /// not so the analysis can be skipped. Offsets and sizes are the file's own numbers.
    static func raw(_ binary: MachOBinary) -> String {
        var out = ["Mach-O raw view — \(binary.url.path)"]
        out.append("File size: \(binary.fileSize) bytes\(binary.isUniversal ? ", universal with \(binary.slices.count) slices" : ", thin")")
        for (index, slice) in binary.slices.enumerated() {
            out.append("")
            out.append("Slice \(index): \(slice.architecture)")
            out.append("  offset        \(slice.offset)")
            out.append("  size          \(slice.size)")
            out.append("  magic         \(slice.header.magic) (\(slice.header.is64Bit ? "64-bit" : "32-bit"), \(slice.header.isLittleEndian ? "little" : "big") endian)")
            out.append(String(format: "  cputype       0x%08x  subtype 0x%08x  %@ / %@",
                              slice.header.cpuType, slice.header.cpuSubtype,
                              slice.header.cpuTypeName, slice.header.cpuSubtypeName))
            out.append(String(format: "  filetype      0x%08x  %@", slice.header.fileType.value, slice.header.fileType.constant))
            out.append("  ncmds         \(slice.header.loadCommandCount)")
            out.append("  sizeofcmds    \(slice.header.loadCommandBytes)")
            out.append(String(format: "  flags         0x%08x  %@", slice.header.rawFlags,
                              slice.header.flags.map(\.constant).joined(separator: " ")))
            out.append("")
            out.append("  Load commands")
            for command in slice.loadCommands {
                out.append(String(format: "   %3d  %-26@ %6d  %@", command.index, command.name,
                                  command.bytes, command.detail ?? ""))
            }
            if !slice.segments.isEmpty {
                out.append("")
                out.append("  Segments and sections")
                for segment in slice.segments {
                    out.append(String(format: "   %-16@ vmaddr 0x%012llx vmsize 0x%010llx fileoff %10llu filesize %10llu  %@",
                                      segment.name, segment.virtualAddress, segment.virtualSize,
                                      segment.fileOffset, segment.fileSize, segment.protection))
                    for section in segment.sections {
                        out.append(String(format: "     %-24@ addr 0x%012llx size 0x%010llx offset %10u flags 0x%08x",
                                          section.name, section.address, section.size, section.offset, section.flags))
                    }
                }
            }
            if let table = slice.symbolTable {
                out.append("")
                out.append("  Symbol table  symoff \(table.symbolOffset) nsyms \(table.symbolCount) stroff \(table.stringOffset) strsize \(table.stringSize)")
            }
        }
        return out.joined(separator: "\n")
    }

    static func markdown(_ binary: MachOBinary, name: String,
                         observations: [MachOObservation] = []) -> String {
        var out = ["# \(name)", ""]
        out.append("| Field | Value |")
        out.append("| --- | --- |")
        out.append("| Type | \(binary.primarySlice.map { "Mach-O \($0.header.fileType.title)" } ?? "Mach-O") |")
        out.append("| Architecture | \(binary.support.title) |")
        out.append("| Architectures | \(binary.architectures.joined(separator: ", ")) |")
        out.append("| File size | \(FileSize.string(binary.fileSize)) |")
        out.append("| Path | `\(binary.url.path)` |")
        out.append("")

        for slice in binary.slices {
            out.append("## \(slice.architecture)")
            out.append("")
            out.append("| Field | Value |")
            out.append("| --- | --- |")
            out.append("| File type | \(slice.header.fileType.title) (`\(slice.header.fileType.constant)`) |")
            out.append("| Platform | \(slice.platform ?? "not declared") |")
            out.append("| Minimum OS | \(slice.minimumOS ?? "not declared") |")
            out.append("| SDK | \(slice.sdk ?? "not declared") |")
            if !slice.build.tools.isEmpty { out.append("| Build tools | \(slice.build.tools.joined(separator: ", ")) |") }
            out.append("| Source version | \(slice.build.sourceVersion ?? "not declared") |")
            out.append("| UUID | `\(slice.build.uuid ?? "not declared")` |")
            out.append("| Flags | \(slice.header.flags.map(\.constant).joined(separator: ", ")) |")
            out.append("| Code signature | \(slice.security.hasCodeSignature ? "present" : "absent") |")
            out.append("| Position independent | \(slice.security.isPositionIndependent ? "yes" : "no") |")
            out.append("| Swift / Objective-C | \(slice.runtime.swift.rawValue) / \(slice.runtime.objectiveC.rawValue) |")
            if let symbols = slice.symbols {
                out.append("| Symbols | \(symbols.total) total, \(symbols.definedExternalCount) defined, \(symbols.undefinedCount) undefined |")
            }
            out.append("")

            if !slice.dependencies.isEmpty {
                out.append("### Linked libraries (\(slice.dependencies.count))")
                out.append("")
                for classification in MachOBinary.Dependency.Classification.ordered {
                    let group = slice.dependencies.filter { $0.classification == classification }
                    guard !group.isEmpty else { continue }
                    out.append("**\(classification.group)**")
                    out.append("")
                    for dependency in group {
                        let resolved = dependency.resolvedPath.map { " → `\($0)`" } ?? ""
                        out.append("- `\(dependency.installName)`\(dependency.isWeak ? " (weak)" : "")\(resolved)")
                    }
                    out.append("")
                }
            }
            if !slice.runtimeSearchPaths.isEmpty {
                out.append("### Runtime search paths")
                out.append("")
                for path in slice.runtimeSearchPaths {
                    out.append("- `\(path.path)`\(path.expanded.map { " → `\($0)`\(path.exists ? "" : " (no such folder)")" } ?? "")")
                }
                out.append("")
            }
            if !slice.segments.isEmpty {
                out.append("### Segments")
                out.append("")
                out.append("| Segment | File bytes | Protection | Sections |")
                out.append("| --- | ---: | --- | ---: |")
                for segment in slice.segments {
                    out.append("| `\(segment.name)` | \(segment.fileSize) | \(segment.protection) | \(segment.sections.count) |")
                }
                out.append("")
            }
        }

        if !observations.isEmpty {
            out.append("## Observations")
            out.append("")
            for observation in observations {
                out.append("- **\(observation.title)** — \(observation.evidence) _(\(observation.tone.rawValue))_")
            }
            out.append("")
        }
        out.append("---")
        out.append("")
        out.append("Read from the file's Mach-O header and load commands by App Anatomy. Nothing was executed, mapped or disassembled.")
        return out.joined(separator: "\n")
    }
}
