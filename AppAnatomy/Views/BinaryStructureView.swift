import SwiftUI

/// Where the binary's bytes go, and what the loader will map.
///
/// Segments and sections are the advanced level, but the size breakdown in front of them is
/// not: "why is this 42 MB" is an ordinary question, and it is answered by the same numbers.
struct BinaryStructureView: View {
    let slice: MachOBinary.Slice

    var body: some View {
        sizeAnatomy
        segments
    }

    private var sizeAnatomy: some View {
        GroupBox("Binary Size") {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Slice Size", value: FileSize.string(Int64(slice.size)))
                ForEach(slice.sizeBreakdown) { component in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(component.name).font(.callout.monospaced())
                            .frame(width: 170, alignment: .leading)
                        Text(FileSize.string(Int64(component.bytes)))
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(width: 80, alignment: .trailing)
                        share(component.bytes)
                        Text(component.detail ?? "").font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
                if !slice.largestSections().isEmpty {
                    DisclosureGroup("Largest sections") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(slice.largestSections()) { section in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text("\(section.segment),\(section.name)").font(.caption.monospaced())
                                        .frame(width: 250, alignment: .leading)
                                    Text(FileSize.string(Int64(section.size)))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.callout)
                }
                Text("Segment sizes are the bytes each takes in the file. __TEXT holds code and constants, __LINKEDIT the tables the linker and the signature need, and anything outside a segment is mostly the code signature.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A plain proportion bar. It carries the same number as the text beside it, for scanning.
    private func share(_ bytes: UInt64) -> some View {
        let fraction = slice.size > 0 ? Double(bytes) / Double(slice.size) : 0
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.tint).frame(width: max(2, geometry.size.width * fraction))
            }
        }
        .frame(width: 90, height: 6)
        .accessibilityLabel("\(Int((fraction * 100).rounded())) percent of the slice")
    }

    private var segments: some View {
        GroupBox("Segments (\(slice.segments.count))") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(slice.segments) { segment in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Virtual Address", value: String(format: "0x%llx", segment.virtualAddress))
                            LabeledContent("Virtual Size", value: FileSize.string(Int64(segment.virtualSize)))
                            LabeledContent("File Offset", value: "\(segment.fileOffset)")
                            LabeledContent("Protection", value: segment.protection)
                            if segment.sections.isEmpty {
                                Text("No sections.").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("Sections (\(segment.sections.count))").font(.callout.weight(.medium)).padding(.top, 4)
                                ForEach(segment.sections) { section in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(section.name).font(.caption.monospaced())
                                            .frame(width: 190, alignment: .leading)
                                        Text(FileSize.string(Int64(section.size)))
                                            .font(.caption).foregroundStyle(.secondary)
                                            .frame(width: 80, alignment: .trailing)
                                        Text(String(format: "0x%llx", section.address))
                                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        }
                        .font(.callout).padding(.vertical, 6)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(segment.name).font(.callout.monospaced())
                                .frame(width: 150, alignment: .leading)
                            // __PAGEZERO occupies no bytes at all; "Zero KB" would read as a
                            // measurement that came out small rather than as nothing to measure.
                            Text(segment.fileSize == 0 ? "No bytes"
                                 : FileSize.string(Int64(segment.fileSize)))
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(width: 80, alignment: .trailing)
                            Text(segment.protection).font(.caption).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The symbol names, read only when this section is opened.
///
/// The counts above the list come from the table headers and are always exact. The names are a
/// separate, heavier read, and a list that had to stop early says so rather than looking whole.
struct BinarySymbolsView: View {
    let slice: MachOBinary.Slice
    let table: MachOSymbolTable?
    let isLoading: Bool
    let issue: String?
    @Binding var search: String
    @Binding var kind: MachOSymbolTable.Symbol.Kind?
    let load: () -> Void

    private var matching: [MachOSymbolTable.Symbol] {
        table?.filtered(search, kind: kind) ?? []
    }

    var body: some View {
        GroupBox("Symbols") {
            VStack(alignment: .leading, spacing: 12) {
                if let table {
                    // Once the names are read, every count comes from that one pass. The header
                    // tables count a debug record as local, which would otherwise have the
                    // summary saying "1 local" directly above "no local names".
                    LabeledContent("Symbol Table Entries", value: "\(table.totalCount)")
                    LabeledContent("Defined and Exported", value: "\(table.exportedCount)")
                    LabeledContent("Undefined (Imported)", value: "\(table.importedCount)")
                    LabeledContent("Local", value: table.localCount > 0 ? "\(table.localCount)" : "None")
                } else if let symbols = slice.symbols {
                    LabeledContent("Symbol Table Entries", value: "\(symbols.total)")
                    LabeledContent("Defined and Exported", value: "\(symbols.definedExternalCount)")
                    LabeledContent("Undefined (Imported)", value: "\(symbols.undefinedCount)")
                    LabeledContent("Local", value: symbols.hasLocalSymbols ? "\(symbols.localCount)" : "None")
                } else {
                    LabeledContent("Symbols", value: "Unavailable")
                    Text("This slice carries no LC_SYMTAB, so no symbol counts can be stated.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let table {
                    debugInformation(table)
                    Divider()
                    HStack(spacing: 10) {
                        TextField("Search symbol names", text: $search).textFieldStyle(.roundedBorder)
                        Picker("Kind", selection: $kind) {
                            Text("All").tag(MachOSymbolTable.Symbol.Kind?.none)
                            ForEach(MachOSymbolTable.Symbol.Kind.allCases, id: \.self) { kind in
                                Text(kind.rawValue).tag(MachOSymbolTable.Symbol.Kind?.some(kind))
                            }
                        }
                        .labelsHidden().fixedSize()
                    }
                    Text("\(matching.count) of \(table.symbols.count) names shown\(table.isTruncated ? ", out of \(table.totalCount) in the table" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(matching.prefix(500)) { symbol in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(symbol.name).font(.caption.monospaced())
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(symbol.kind.rawValue).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if matching.count > 500 {
                        Text("Showing the first 500 matches. Narrow the search to see the rest.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if table.isTruncated {
                        Text("This binary has more symbols than the reader keeps in memory at once; the counts above remain exact.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if isLoading {
                    ProgressView("Reading symbol names…")
                } else if let issue {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                } else if slice.symbols != nil {
                    Button("Read Symbol Names", systemImage: "text.magnifyingglass", action: load)
                    Text("The names are a separate read, skipped until asked for: a large framework carries hundreds of thousands of them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// What the symbol table says about debug information, without calling any of it a fault.
    private func debugInformation(_ table: MachOSymbolTable) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Debug Information").font(.callout.weight(.medium))
            LabeledContent("Local Symbol Names", value: table.isStripped ? "Stripped" : "\(table.localCount) present")
            LabeledContent("Debug Records", value: table.hasDebugSymbols
                           ? "\(table.debugCount) entr\(table.debugCount == 1 ? "y" : "ies")" : "Not embedded")
            Text(table.isStripped
                 ? "Release builds are normally shipped stripped of local names. This is not a fault and not a sign of anything hidden."
                 : "Local symbol names are present, which is usual for a debug build or an unstripped release.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The raw structural values, for a reader who wants the file's own numbers.
struct BinaryRawView: View {
    let binary: MachOBinary
    let slice: MachOBinary.Slice

    var body: some View {
        GroupBox("Mach-O Header") {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Magic", value: slice.header.magic)
                LabeledContent("CPU Type", value: "\(slice.header.cpuTypeName) (\(String(format: "0x%08x", slice.header.cpuType)))")
                LabeledContent("CPU Subtype", value: "\(slice.header.cpuSubtypeName) (\(String(format: "0x%08x", slice.header.cpuSubtype)))")
                LabeledContent("File Type", value: "\(slice.header.fileType.title) (\(slice.header.fileType.constant))")
                LabeledContent("Load Commands", value: "\(slice.header.loadCommandCount) in \(slice.header.loadCommandBytes) bytes")
                LabeledContent("Byte Order", value: slice.header.isLittleEndian ? "Little endian" : "Big endian")
                LabeledContent("Flags", value: String(format: "0x%08x", slice.header.rawFlags))
                ForEach(slice.header.flags) { flag in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(flag.constant).font(.caption.monospaced())
                            .frame(width: 220, alignment: .leading)
                        Text(flag.explanation).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Load Commands (\(slice.loadCommands.count))") {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(slice.loadCommands) { command in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(command.index)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            .frame(width: 28, alignment: .trailing)
                        Text(command.name).font(.caption.monospaced())
                            .frame(width: 220, alignment: .leading)
                        Text(command.detail ?? "").font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text("\(command.bytes) B").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Raw Values") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Every structural value the parser read, in the file's own numbers. This view is secondary: the analysis above is the point of the feature, not a wrapper around otool.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    Text(MachOExport.raw(binary))
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
