import AppKit
import SwiftUI

/// What a Mach-O binary is, how it was built, what it depends on, and where it sits in the app.
///
/// The disclosure is progressive and the order is deliberate. Overview answers the questions a
/// reader arrives with — will it run on this Mac, what does it load, how old is it, is it signed
/// — without anyone reading a load command. Dependencies, Runtime, Security and Structure each
/// take one of those further. Symbols and Relationships cost real work and are only done when
/// asked for. Raw is last, because this is not a viewer for `otool` output: every raw value
/// there is paired with what it means.
///
/// Opening a dependency replaces the subject and pushes the old one onto a back stack, so the
/// chain from an executable through its frameworks can be walked without leaving the sheet.
struct BinaryAnatomyView: View {
    let name: String
    let binary: MachOBinary
    let signature: CodeSignature?
    let isCheckingSignature: Bool
    /// The bundle's other Mach-O components, which is what makes "used by" answerable.
    var components: [AnatomyNode] = []
    /// Takes the reader to the application's Security section, where signing is reported in full.
    var showApplicationSecurity: (() -> Void)?
    let dismiss: () -> Void

    enum Section: String, CaseIterable {
        case overview = "Overview", dependencies = "Dependencies", runtime = "Runtime"
        case security = "Security", structure = "Structure", symbols = "Symbols"
        case relationships = "Relationships", raw = "Raw"
    }

    /// A binary the reader walked to, with what has been learned about it so far.
    private struct Subject {
        let name: String
        let binary: MachOBinary
        var signature: CodeSignature?
        var isCheckingSignature: Bool
    }

    @State private var section: Section = .overview
    @State private var architecture: String?
    @State private var stack: [Subject] = []
    @State private var dependencySearch = ""
    @State private var symbolSearch = ""
    @State private var symbolKind: MachOSymbolTable.Symbol.Kind?
    @State private var symbolTable: MachOSymbolTable?
    @State private var isReadingSymbols = false
    @State private var symbolIssue: String?
    @State private var analysis: MachOBundleAnalysis?
    @State private var isAnalysing = false
    @State private var analysisIssue: String?
    @State private var comparison: MachOComparison?
    @State private var notice: String?

    private var subject: Subject {
        stack.last ?? Subject(name: name, binary: binary, signature: signature,
                              isCheckingSignature: isCheckingSignature)
    }

    private var slice: MachOBinary.Slice? {
        let binary = subject.binary
        if let architecture, let match = binary.slices.first(where: { $0.architecture == architecture }) {
            return match
        }
        return binary.primarySlice
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Picker("Section", selection: $section) {
                ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let slice {
                        content(slice)
                    } else {
                        ContentUnavailableView("No Mach-O Image", systemImage: "questionmark.square.dashed",
                                               description: Text("No architecture in this file could be read as Mach-O."))
                    }
                }
                .labeledContentStyle(InspectionFieldStyle(labelWidth: 180))
                .textSelection(.enabled)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 860, height: 700)
        .sheet(isPresented: Binding(get: { comparison != nil }, set: { if !$0 { comparison = nil } })) {
            if let comparison {
                BinaryComparisonView(comparison: comparison) { self.comparison = nil }
            }
        }
        .task(id: stack.count) {
            adoptDefaultArchitecture()
            await loadSignatureForPushedSubject()
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            if !stack.isEmpty {
                Button("Back", systemImage: "chevron.backward") { stack.removeLast(); resetPerBinaryState() }
                    .labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Back to \(stack.count == 1 ? name : stack[stack.count - 2].name)")
            }
            Image(systemName: "cube.transparent").font(.title2).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(subject.name).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if subject.binary.slices.count > 1 {
                Picker("Architecture", selection: $architecture) {
                    ForEach(subject.binary.slices) { slice in
                        Text(slice.architecture).tag(String?.some(slice.architecture))
                    }
                }
                .labelsHidden().fixedSize()
                .onChange(of: architecture) { _, _ in resetSliceState() }
                .help("The analysis below describes one architecture at a time.")
            }
            exportMenu
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var subtitle: String {
        let type = slice.map { "Mach-O \($0.header.fileType.title)" } ?? "Mach-O"
        return "\(type) · \(subject.binary.support.title) · \(subject.binary.url.path)"
    }

    private var exportMenu: some View {
        Menu {
            Button("Copy Summary") { copy(MachOExport.summary(subject.binary, name: subject.name)) }
            Button("Copy as Markdown") { copy(markdown) }
            Button("Copy as JSON") {
                do { copy(try MachOExport.json(subject.binary)) }
                catch { notice = "The analysis could not be encoded: \(error.localizedDescription)" }
            }
            Divider()
            Button("Export JSON…") { save(suggested: "\(subject.name).json") { try MachOExport.json(subject.binary) } }
            Button("Export Markdown…") { save(suggested: "\(subject.name).md") { markdown } }
            Divider()
            Button("Compare With Another Binary…") { compare() }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let notice {
                Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    // MARK: - Sections

    @ViewBuilder
    private func content(_ slice: MachOBinary.Slice) -> some View {
        switch section {
        case .overview:
            overview(slice)
            architectures
            build(slice)
            insights(slice)
        case .dependencies:
            BinaryDependencyList(slice: slice, search: $dependencySearch) { open($0) }
            BinarySearchPathList(slice: slice)
        case .runtime:
            runtime(slice)
        case .security:
            security(slice)
        case .structure:
            BinaryStructureView(slice: slice)
        case .symbols:
            BinarySymbolsView(slice: slice, table: symbolTable, isLoading: isReadingSymbols,
                              issue: symbolIssue, search: $symbolSearch, kind: $symbolKind,
                              load: { Task { await readSymbols(slice) } })
        case .relationships:
            BinaryRelationshipsView(
                currentPath: subject.binary.url.standardizedFileURL.path,
                analysis: analysis, isAnalysing: isAnalysing, issue: analysisIssue,
                analyze: { Task { await analyzeBundle() } },
                open: { open($0) })
        case .raw:
            BinaryRawView(binary: subject.binary, slice: slice)
        }
        Text("Everything here is read from the file's header and load commands. Nothing was mapped, loaded or executed, and no disassembly was performed. Dependencies are resolved by following dyld's search rules on this Mac; a library Apple ships in the shared cache has no file on disk and is reported as such.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func overview(_ slice: MachOBinary.Slice) -> some View {
        GroupBox("Binary Overview") {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Type", value: "Mach-O \(slice.header.fileType.title)")
                LabeledContent("Architecture", value: subject.binary.support.title)
                LabeledContent("Architectures", value: subject.binary.architectures.joined(separator: ", "))
                LabeledContent("File Size", value: FileSize.string(subject.binary.fileSize))
                LabeledContent("Minimum \(slice.platform ?? "OS")", value: slice.minimumOS ?? "Not declared")
                LabeledContent("Built With SDK", value: slice.sdk ?? "Not declared")
                LabeledContent("Code Signature", value: codeSignatureSummary(slice))
                LabeledContent("Hardened Runtime", value: hardenedRuntimeSummary)
                if let note = subject.binary.support.note {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var architectures: some View {
        if subject.binary.slices.count > 1 {
            GroupBox("Universal Binary") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(subject.binary.slices) { slice in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(slice.architecture).font(.callout.weight(.medium))
                            LabeledContent("CPU Subtype", value: slice.header.cpuSubtypeName)
                            LabeledContent("Offset", value: "\(slice.offset) bytes")
                            LabeledContent("Slice Size", value: FileSize.string(Int64(slice.size)))
                        }
                        .font(.callout)
                    }
                    Text("Each slice is a whole Mach-O image with its own load commands. The picker in the header chooses which one the rest of this sheet describes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func build(_ slice: MachOBinary.Slice) -> some View {
        GroupBox("Build") {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Platform", value: slice.platform ?? "Not declared")
                LabeledContent("Minimum OS", value: slice.minimumOS ?? "Not declared")
                LabeledContent("SDK", value: slice.sdk ?? "Not declared")
                if !slice.build.tools.isEmpty {
                    LabeledContent("Build Tools", value: slice.build.tools.joined(separator: ", "))
                }
                LabeledContent("Source Version", value: slice.build.sourceVersion ?? "Not declared")
                LabeledContent("UUID", value: slice.build.uuid ?? "Not declared")
                if let identifier = slice.identifier { LabeledContent("Install Name", value: identifier) }
                if let linker = slice.dynamicLinker { LabeledContent("Dynamic Linker", value: linker) }
                if let source = slice.build.source, source != "LC_BUILD_VERSION" {
                    Text("Version information comes from \(source), the form used before 2018. It carries no platform tool versions.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func insights(_ slice: MachOBinary.Slice) -> some View {
        let observations = MachOObservations.interesting(subject.binary, slice: slice)
        return GroupBox("Binary Insights") {
            VStack(alignment: .leading, spacing: 10) {
                if observations.isEmpty {
                    Text("Nothing about this binary stands out from the ordinary.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(observations) { observation(for: $0) }
                Text("These are facts about the file, not judgements about it. An Intel-only binary or an unusual search path is worth knowing and means nothing is wrong.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func runtime(_ slice: MachOBinary.Slice) -> some View {
        GroupBox("Languages and Runtime") {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Swift", value: slice.runtime.swift.rawValue)
                LabeledContent("Objective-C", value: slice.runtime.objectiveC.rawValue)
                LabeledContent("C / C++", value: slice.runtime.cFamily.rawValue)
                if !slice.runtime.swiftMetadata.isEmpty {
                    Divider()
                    Text("Swift Runtime").font(.callout.weight(.medium))
                    LabeledContent("Type Records", value: "\(slice.runtime.swiftMetadata.types)")
                    LabeledContent("Protocol Conformances", value: "\(slice.runtime.swiftMetadata.protocolConformances)")
                    LabeledContent("Protocol Descriptors", value: "\(slice.runtime.swiftMetadata.protocols)")
                }
                if !slice.runtime.objectiveCMetadata.isEmpty {
                    Divider()
                    Text("Objective-C Runtime").font(.callout.weight(.medium))
                    LabeledContent("Classes", value: "\(slice.runtime.objectiveCMetadata.classes)")
                    LabeledContent("Categories", value: "\(slice.runtime.objectiveCMetadata.categories)")
                    LabeledContent("Protocols", value: "\(slice.runtime.objectiveCMetadata.protocols)")
                    LabeledContent("Selector References", value: "\(slice.runtime.objectiveCMetadata.selectorReferences)")
                    Text("Counted from the pointer arrays the runtime sections hold. No class is named or described: this is not a class dump.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !slice.runtime.evidence.isEmpty {
                    Divider()
                    DisclosureGroup("Evidence (\(slice.runtime.evidence.count))") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(slice.runtime.evidence) { piece in
                                Label("\(piece.subject): \(piece.description)", systemImage: "checkmark")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.callout)
                }
                Text("A runtime is reported from the metadata sections and libraries the binary carries. That shows which runtimes are linked in, not which language the source was written in; plain C leaves no marker of its own, so it cannot be answered here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func security(_ slice: MachOBinary.Slice) -> some View {
        GroupBox("Security Properties") {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Code Signature", value: slice.security.hasCodeSignature
                    ? "Present\(slice.security.codeSignatureBytes.map { " · \(FileSize.string(Int64($0)))" } ?? "")"
                    : "Not present")
                LabeledContent("Position Independent", value: slice.security.isPositionIndependent ? "Enabled (MH_PIE)" : "Disabled")
                LabeledContent("Hardened Runtime", value: hardenedRuntimeSummary)
                LabeledContent("Executable Stack", value: slice.security.allowsStackExecution ? "Allowed (MH_ALLOW_STACK_EXECUTION)" : "Not allowed")
                LabeledContent("App Extension Safe", value: slice.security.isAppExtensionSafe ? "Declared" : "Not declared")
                LabeledContent("Encrypted Region", value: encryptionSummary(slice))
                if let signature = subject.signature {
                    Divider()
                    Text("This File's Signature").font(.callout.weight(.medium))
                    LabeledContent("Signature", value: signature.presence.rawValue)
                    LabeledContent("Static Validation", value: signature.validation.rawValue)
                    LabeledContent("Signing Identifier", value: signature.identifier ?? "Not available")
                    LabeledContent("Team ID", value: signature.teamID ?? "Not available")
                    LabeledContent("Sandbox Entitlement", value: signature.sandbox.rawValue)
                    LabeledContent("Notarization", value: signature.distribution.rawValue)
                    if !signature.entitlements.isEmpty {
                        DisclosureGroup("Entitlements (\(signature.entitlements.count))") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(signature.entitlements) { entitlement in
                                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                                        Text(entitlement.title).font(.caption)
                                            .frame(width: 280, alignment: .leading)
                                        Text(entitlement.value.display).font(.caption).foregroundStyle(.secondary)
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.callout)
                    }
                } else if subject.isCheckingSignature {
                    ProgressView("Checking this file's signature…").font(.callout)
                }
                if let showApplicationSecurity {
                    Button("View Code Signature", systemImage: "signature") { showApplicationSecurity() }
                        .buttonStyle(.link)
                }
                Text("These are the binary's own declarations, read from its header and load commands, together with the signing data for this file. They are not a Gatekeeper, notarization or malware verdict.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        GroupBox("Security Observations") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(MachOObservations.security(slice, signature: subject.signature)) { observation(for: $0) }
                Text("Each observation names the fact it rests on, so it can be checked rather than trusted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func observation(for observation: MachOObservation) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: observation.symbol).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(observation.title).font(.callout)
                Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func codeSignatureSummary(_ slice: MachOBinary.Slice) -> String {
        if let signature = subject.signature { return signature.presence.rawValue }
        if subject.isCheckingSignature { return "Checking…" }
        return slice.security.hasCodeSignature ? "Signature present in the binary" : "No LC_CODE_SIGNATURE"
    }

    /// The Mach-O header cannot answer this; the signature can, so it is the only source used.
    private var hardenedRuntimeSummary: String {
        if let signature = subject.signature { return signature.hardenedRuntime.rawValue }
        return subject.isCheckingSignature ? "Checking…" : "Unknown"
    }

    private func encryptionSummary(_ slice: MachOBinary.Slice) -> String {
        switch slice.security.encryption {
        case .yes: "Yes — an encrypted region is declared"
        case .no: "No — the encryption command declares none"
        case .unknown: "Not declared"
        }
    }

    // MARK: - Work

    /// Opens another binary in place, keeping the way back.
    private func open(_ url: URL) {
        notice = nil
        Task {
            do {
                let opened = try await MachOCache.shared.details(at: url)
                guard !opened.slices.isEmpty else {
                    notice = "\(url.lastPathComponent) holds no Mach-O image this inspector can read."
                    return
                }
                stack.append(Subject(name: url.lastPathComponent, binary: opened,
                                     signature: nil, isCheckingSignature: true))
                resetPerBinaryState()
            } catch {
                notice = "\(url.lastPathComponent) could not be read: \(error.localizedDescription)"
            }
        }
    }

    /// The picker shows the slice being described, which means its selection has to match one
    /// of its own tags from the first render. A `nil` selection matches no tag and draws an
    /// empty control, so the native slice is adopted as soon as the subject is known.
    private func adoptDefaultArchitecture() {
        let available = subject.binary.slices.map(\.architecture)
        if architecture == nil || !available.contains(architecture!) {
            architecture = subject.binary.primarySlice?.architecture
        }
    }

    /// Per-binary results must not outlive the binary they describe.
    private func resetPerBinaryState() {
        resetSliceState()
        analysis = nil
        analysisIssue = nil
        architecture = nil
    }

    /// What belongs to one slice rather than to the file: switching architecture invalidates the
    /// symbol names, and nothing else.
    private func resetSliceState() {
        symbolTable = nil
        symbolIssue = nil
        symbolSearch = ""
        symbolKind = nil
    }

    private func loadSignatureForPushedSubject() async {
        guard let index = stack.indices.last, stack[index].signature == nil else { return }
        let url = stack[index].binary.url
        let checked = try? await Task.detached(priority: .utility) {
            try SecurityInspector().inspect(at: url)
        }.value
        guard stack.indices.contains(index), stack[index].binary.url == url else { return }
        stack[index].signature = checked
        stack[index].isCheckingSignature = false
    }

    private func readSymbols(_ slice: MachOBinary.Slice) async {
        guard !isReadingSymbols else { return }
        isReadingSymbols = true
        symbolIssue = nil
        defer { isReadingSymbols = false }
        let url = subject.binary.url
        do {
            let table = try await Task.detached(priority: .userInitiated) {
                try MachOInspector.symbols(at: url, slice: slice)
            }.value
            guard subject.binary.url == url else { return }
            symbolTable = table
        } catch is CancellationError {
        } catch {
            symbolIssue = "The symbol table could not be read: \(error.localizedDescription)"
        }
    }

    private func analyzeBundle() async {
        guard !isAnalysing else { return }
        isAnalysing = true
        analysisIssue = nil
        defer { isAnalysing = false }
        let url = subject.binary.url
        let components = components
        do {
            let built = try await Task.detached(priority: .userInitiated) {
                try MachOBundleAnalyzer().analyze(entry: url, components: components)
            }.value
            guard subject.binary.url == url else { return }
            analysis = built
        } catch is CancellationError {
        } catch {
            analysisIssue = "The dependencies could not be followed: \(error.localizedDescription)"
        }
    }

    private var markdown: String {
        MachOExport.markdown(subject.binary, name: subject.name,
                             observations: slice.map {
                                 MachOObservations.interesting(subject.binary, slice: $0)
                                     + MachOObservations.security($0, signature: subject.signature)
                             } ?? [])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = "Copied to the clipboard."
    }

    private func save(suggested: String, _ build: () throws -> String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(try build().utf8).write(to: url)
            notice = "Exported to \(url.lastPathComponent)."
        } catch {
            notice = "The export could not be written: \(error.localizedDescription)"
        }
    }

    /// Compares this binary with another chosen from disk — an older build, or a shipped copy.
    private func compare() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose another Mach-O binary to compare with \(subject.name)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let other = try MachOInspector.details(at: url)
            guard !other.slices.isEmpty else {
                notice = "\(url.lastPathComponent) holds no Mach-O image this inspector can read."
                return
            }
            comparison = MachOComparison.compare(subject.binary, other,
                                                 leftName: subject.name, rightName: url.lastPathComponent)
        } catch {
            notice = "\(url.lastPathComponent) could not be read: \(error.localizedDescription)"
        }
    }
}
