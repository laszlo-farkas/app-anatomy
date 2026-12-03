import AppKit
import SwiftUI

/// The filesystem objects the selected application's processes were observed holding open.
///
/// Every sentence, every grouping decision and every ordering rule lives in
/// `OpenFilesPresentation`, which is testable; this draws what that decided. The split is not
/// ceremony — the difference between "opened for writing" and "wrote" is the whole argument of
/// this feature, and it belongs somewhere a test can hold it still.
struct OpenFilesView: View {
    let application: InstalledApplication
    let executableName: String?
    /// Where to send somebody when another inspector owns the answer.
    var show: ((InspectionSection) -> Void)?

    // Each runtime pane owns a session, so Files, Network and Live Anatomy each run their own
    // process discovery over their own population. Within one pane the population is shared
    // between the inspectors, which is what makes a snapshot internally consistent; across panes
    // it is not, so two of them can describe slightly different moments. Hoisting the session to
    // the detail view would mean one sampling cadence for three panes that sample different
    // things, which is a change to how the panes are composed rather than a fix to this one.
    @State private var session = LiveSession()
    @State private var sampledApplication: URL?
    @State private var isAutoRefreshing = true
    @State private var searchText = ""
    /// Which reading of the same filesystem question is showing. Two observations of one
    /// subject, not two features: descriptors and mappings are both "what is this application
    /// holding right now", and a reader should not have to leave the pane to see the other one.
    @State private var reading = Reading.descriptors
    @State private var selected: FileObjectIdentity?
    /// Groups the reader has opened or closed, over the presentation's default. Kept across
    /// refreshes on purpose: a pane that re-collapsed itself every three seconds would be
    /// unusable while the application is doing anything.
    @State private var overriddenExpansion: [FileRelationship: Bool] = [:]

    private static let interval = Duration.seconds(3)

    /// The two readings this pane can show.
    enum Reading: String, CaseIterable, Identifiable {
        case descriptors = "Open Descriptors"
        case mappings = "Memory Mappings"
        var id: String { rawValue }
    }

    private var mappingPresentation: MemoryMappingsPresentation {
        MemoryMappingsPresentation(snapshot: session.memoryMappings, openFiles: session.openFiles,
                                   hasSampled: session.hasSampled, searchText: searchText)
    }

    private var presentation: OpenFilesPresentation {
        OpenFilesPresentation(snapshot: session.openFiles, hasSampled: session.hasSampled,
                              searchText: searchText)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .task(id: SamplingKey(application: application.id, continuous: isAutoRefreshing)) {
            if sampledApplication != application.id {
                session.reset()
                sampledApplication = application.id
                searchText = ""
                selected = nil
                overriddenExpansion = [:]
            }
            repeat {
                await session.sampleProcessesAndFiles(target)
                guard isAutoRefreshing else { break }
                try? await Task.sleep(for: Self.interval)
            } while !Task.isCancelled && isAutoRefreshing
        }
    }

    private var target: LiveTarget {
        LiveTarget(application, executableName: executableName)
    }

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Open Files").font(.headline)
            Picker("Reading", selection: $reading) {
                ForEach(Reading.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .accessibilityLabel("Reading")
            if !isAutoRefreshing {
                ProgressView().controlSize(.small).opacity(session.isSampling ? 1 : 0)
            }
            Spacer()
            Toggle("Refresh Continuously", isOn: $isAutoRefreshing)
                .toggleStyle(.switch).controlSize(.small)
            Button("Sample Now", systemImage: "arrow.clockwise") {
                Task { await session.sampleProcessesAndFiles(target) }
            }
            .labelStyle(.iconOnly)
            .disabled(isAutoRefreshing || session.isSampling)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let failure = session.failure {
            ContentUnavailableView("Open Files Unavailable", systemImage: "exclamationmark.triangle",
                                   description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if reading == .mappings {
            let model = mappingPresentation
            switch model.state {
            case .awaitingFirstSample:
                ProgressView("Reading memory regions…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .notRunning:
                notRunningMappings(model)
            case .observed, .nothingObserved, .nothingInspected:
                mappingList(model)
            }
        } else {
            let model = presentation
            switch model.state {
            case .awaitingFirstSample:
                ProgressView("Sampling open files…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .notRunning:
                notRunning(model)
            case .observed, .nothingObserved, .nothingInspected:
                list(model)
            }
        }
    }

    private func notRunning(_ model: OpenFilesPresentation) -> some View {
        ContentUnavailableView {
            Label("Not Running", systemImage: "moon.zzz")
        } description: {
            Text(model.emptyMessage ?? "")
        } actions: {
            Button("Open") {
                NSWorkspace.shared.openApplication(at: application.url, configuration: .init())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The reading as a list.
    ///
    /// A `List` of `Section`s rather than a `LazyVStack` of `DisclosureGroup`s, and the reason is
    /// accessibility rather than appearance. The stack produced a deep tree of anonymous
    /// containers with no row semantics, and because each disclosure held a plain `VStack` the
    /// hundred-odd rows of a large group were all built at once — one pane of Visual Studio Code
    /// came to well over a thousand elements, which is where an accessibility walk stopped
    /// answering at all. A `List` gives rows that are rows, sections that are sections, and
    /// content that is built when it is shown.
    private func list(_ model: OpenFilesPresentation) -> some View {
        List {
            Section { summary(model) }
            if let message = model.emptyMessage {
                Section {
                    Label(message, systemImage: model.state == .nothingObserved
                          ? "checkmark.circle" : "questionmark.circle")
                }
            }
            if model.isFilteredToNothing {
                Section {
                        Label("No filesystem object matches “\(searchText)”.",
                              systemImage: "magnifyingglass")
                }
            }
            ForEach(model.groups) { group in
                section(group, model: model)
            }
            absences(model)
            capabilities(model)
            Section { context(model) }
        }
        .listStyle(.inset)
        .searchable(text: $searchText, placement: .toolbar,
                    prompt: "Path, process or component")
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Summary

    private func summary(_ model: OpenFilesPresentation) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 28) {
                    statistic("Filesystem Objects", "\(model.objectCount)")
                    statistic("Open Descriptors", "\(model.descriptorCount)")
                    statistic("Processes Inspected",
                              "\(model.coverage.inspectedProcessCount) of \(model.coverage.discoveredProcessCount)")
                    Spacer(minLength: 0)
                }
                Text(model.summary).font(.callout)
                coverage(model)
            }
            .padding(8)
        }
    }

    /// Quiet when everything was reached, and impossible to miss when it was not.
    @ViewBuilder
    private func coverage(_ model: OpenFilesPresentation) -> some View {
        let extent = model.coverage.extent
        if extent == .complete {
            Text(model.coverage.summary).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Label {
                Text(model.coverage.summary).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: extent.symbol)
            }
            .font(.callout)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func statistic(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Memory mappings

    private func notRunningMappings(_ model: MemoryMappingsPresentation) -> some View {
        ContentUnavailableView {
            Label("Not Running", systemImage: "moon.zzz")
        } description: {
            Text(model.emptyMessage ?? "")
        } actions: {
            Button("Open") {
                NSWorkspace.shared.openApplication(at: application.url, configuration: .init())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func mappingList(_ model: MemoryMappingsPresentation) -> some View {
        List {
            Section { mappingSummary(model) }
            if let message = model.emptyMessage {
                Section {
                    Label(message, systemImage: model.state == .nothingObserved
                          ? "checkmark.circle" : "questionmark.circle")
                }
            }
            if model.isFilteredToNothing {
                Section {
                    Label("No mapped filesystem object matches “\(searchText)”.",
                          systemImage: "magnifyingglass")
                }
            }
            ForEach(model.groups) { group in
                Section(isExpanded: mappingExpansion(for: group)) {
                    ForEach(group.objects) { record in
                        mappingRow(record, model: model)
                    }
                } header: {
                    HStack(spacing: 8) {
                        Image(systemName: group.relationship.symbol).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(group.title).font(.headline)
                        Text("\(group.count)").font(.caption).monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(group.accessibilityHeading))
                    .accessibilityHint(Text(group.relationship.explanation))
                    .accessibilityAddTraits(.isHeader)
                }
                .help(group.relationship.explanation)
            }
            mappingAbsences(model)
            Section { mappingContext(model) }
        }
        .listStyle(.inset)
        .searchable(text: $searchText, placement: .toolbar,
                    prompt: "Path, process or object identity")
        // Claiming the space is not decoration: the scene is `.windowResizability(.automatic)`,
        // so a pane that does not fill the room it is given lets the window shrink to the ideal
        // size of its content — which collapsed the whole window to a title bar when this
        // reading was selected.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func mappingExpansion(for group: MemoryMappingsPresentation.Group) -> Binding<Bool> {
        Binding(
            get: { overriddenExpansion[group.relationship] ?? !group.isCollapsedByDefault },
            set: { overriddenExpansion[group.relationship] = $0 })
    }

    private func mappingSummary(_ model: MemoryMappingsPresentation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 28) {
                statistic("Mapped Objects", "\(model.objectCount)")
                statistic("Memory Regions", "\(model.regionCount)")
                statistic("Processes Inspected",
                          "\(model.coverage.inspectedProcessCount) of \(model.coverage.discoveredProcessCount)")
                Spacer(minLength: 0)
            }
            Text(model.summary).font(.callout)
            Text(model.samplingExplanation).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = model.coverageNotice {
                Label {
                    Text(notice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: model.coverage.extent.symbol)
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(8)
    }

    /// One mapped object. Every word here is an observation: regions, processes, address space.
    private func mappingRow(_ record: MappedFileRecord,
                            model: MemoryMappingsPresentation) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.holders(of: record)) { holder in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(holder.summary).font(.callout)
                        ForEach(holder.mappings) { mapping in
                            HStack(spacing: 12) {
                                Text(String(format: "0x%llx", mapping.address))
                                    .font(.caption.monospaced())
                                Text(MemorySize.string(Int64(clamping: mapping.size)))
                                    .font(.caption).monospacedDigit()
                                Text(mapping.protectionDescription).font(.caption.monospaced())
                                Text(mapping.sharing).font(.caption).foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Region at \(String(format: "0x%llx", mapping.address)), \(MemorySize.string(Int64(clamping: mapping.size))), protection \(mapping.protectionDescription), \(mapping.sharing)")
                        }
                    }
                }
                ForEach(record.observedPaths) { path in
                    Text(path.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if path.path == record.bundleNameObservation?.path,
                       let correspondence = record.bundleCorrespondence {
                        Text(correspondence.explanation).font(.caption)
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 4)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(record.name).font(.callout)
                    if record.isExecutable {
                        Text("executable").font(.caption2).foregroundStyle(.secondary)
                    }
                    if record.isDeletedButMapped {
                        Text("name removed").font(.caption2).foregroundStyle(.secondary)
                    }
                    // The same answer the descriptor reading shows, from the same observation.
                    if let badge = record.bundleCorrespondence?.badge {
                        Text(badge.lowercased()).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("\(record.regionCount)").font(.callout.weight(.semibold)).monospacedDigit()
                    Text(record.regionCount == 1 ? "region" : "regions")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Text("\(record.processCount) \(record.processCount == 1 ? "process" : "processes")")
                    // Never a bare byte count: beside a process count it would read as memory
                    // used, and address space is not memory.
                    Text(MemoryMappingsPresentation.addressSpaceDescription(record.mappedAddressSpace))
                    // Two observations of one object, side by side, with nothing between them
                    // that would say one caused the other.
                    if let descriptors = model.openDescriptorCount(for: record) {
                        Text("also held open · \(descriptors) \(descriptors == 1 ? "descriptor" : "descriptors")")
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            // A disclosure label is announced as a heading unless it is told otherwise, and a
            // heading is not what this is: it is a row that opens. The descriptor reading's rows
            // are buttons, and the two readings of one pane should not disagree about that.
            .accessibilityElement(children: .combine)
            .accessibilityRemoveTraits(.isHeader)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(model.accessibilityLabel(for: record)))
        }
    }

    @ViewBuilder
    private func mappingAbsences(_ model: MemoryMappingsPresentation) -> some View {
        if !model.absentReadings.isEmpty {
            Section("Processes That Could Not Be Read") {
                ForEach(model.absentReadings) { reading in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(reading.processName) · PID \(reading.process.pid, format: .number.grouping(.never))")
                            .font(.callout)
                        if let absence = reading.mappings.absence {
                            Text(absence.explanation).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func mappingContext(_ model: MemoryMappingsPresentation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let notice = model.anonymousNotice {
                Text(notice).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.unidentifiedNotice {
                Text(notice).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.incompleteNotice {
                Text(notice).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }

    // MARK: Groups

    private func section(_ group: OpenFilesPresentation.Group,
                         model: OpenFilesPresentation) -> some View {
        Section(isExpanded: expansion(for: group)) {
            ForEach(group.objects) { record in
                row(record, model: model)
            }
        } header: {
            HStack(spacing: 8) {
                Image(systemName: group.relationship.symbol).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(group.title).font(.headline)
                Text("\(group.count)").font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
            // Spoken as one heading rather than as three fragments, and it says what the
            // location means as well as how many objects sit under it.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(group.accessibilityHeading))
            .accessibilityHint(Text(group.relationship.explanation))
            .accessibilityAddTraits(.isHeader)
        }
        .help(group.relationship.explanation)
    }

    private func expansion(for group: OpenFilesPresentation.Group) -> Binding<Bool> {
        Binding(
            get: { overriddenExpansion[group.relationship] ?? !group.isCollapsedByDefault },
            set: { overriddenExpansion[group.relationship] = $0 })
    }

    // MARK: Object row

    private func row(_ record: OpenFileRecord, model: OpenFilesPresentation) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: record.kind == .directory ? "folder" : "doc")
                    .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                Text(record.name).font(.headline).lineLimit(1).truncationMode(.middle)
                if record.isDeletedButOpen {
                    Text("Deleted, still open").font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                if let badge = record.bundleCorrespondence?.badge {
                    Text(badge).font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Spacer(minLength: 8)
                if let bytes = record.sizeBytes, record.kind == .regularFile {
                    Text(FileSize.string(bytes))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text(record.displayPath).font(.caption.monospaced()).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
            HStack(spacing: 10) {
                detailText(record.processCount == 1 ? "1 process" : "\(record.processCount) processes")
                detailText(record.descriptorCount == 1
                           ? "1 descriptor" : "\(record.descriptorCount) descriptors")
                if let access = accessSummary(record) { detailText(access) }
                if record.observedPaths.count > 1 {
                    detailText("\(record.observedPaths.count) observed paths")
                }
                Spacer(minLength: 0)
                Button(selected == record.object ? "Hide Details" : "Details") {
                    selected = selected == record.object ? nil : record.object
                }
                .buttonStyle(.link).font(.caption)
            }
            if selected == record.object {
                detail(record, model: model)
            }
        }
        .padding(.vertical, 6)
        // One element for the row's own summary, so a reader hears a sentence rather than eight
        // fragments — but `combine` rather than `ignore`, because ignoring the children also
        // takes away the Details control, and a row somebody can hear but cannot open is a row
        // whose evidence they cannot reach. When the detail is open the children stay separate,
        // since combining the paths, the holders and the object into one utterance would bury
        // exactly what this pane exists to show.
        .accessibilityElement(children: selected == record.object ? .contain : .combine)
        .accessibilityLabel(Text(model.accessibilityLabel(for: record)))
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.displayPath)])
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(record.displayPath, forType: .string)
            }
        }
    }

    private func detailText(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }

    /// The access modes across every descriptor on this object, never more than the flags say.
    private func accessSummary(_ record: OpenFileRecord) -> String? {
        let modes = record.descriptors.compactMap(\.access.value)
        guard !modes.isEmpty else { return nil }
        let distinct = Set(modes)
        if distinct.count == 1, let only = distinct.first { return "Access: \(only.shortDescription)" }
        return "Access: mixed"
    }

    // MARK: Object detail

    private func detail(_ record: OpenFileRecord, model: OpenFilesPresentation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Observed Paths").font(.caption.bold())
                ForEach(record.observedPaths) { observed in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(observed.path).font(.caption.monospaced())
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Image(systemName: observed.relationship.symbol)
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(observed.relationship.rawValue)
                            if let confidence = observed.confidence {
                                Text("· \(confidence.level.rawValue)").foregroundStyle(.tertiary)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        Text(observed.relationship.explanation)
                            .font(.caption).foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                        // Only under the name that was actually resolved. The reading asks
                        // about the bundle name and no other, so no other path may show an
                        // answer it was never given.
                        if observed.relationship == .insideApplicationBundle,
                           observed.path == record.bundleNameObservation?.path,
                           let correspondence = record.bundleCorrespondence {
                            Text(correspondence.explanation)
                                .font(.caption).foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Opened By").font(.caption.bold())
                ForEach(model.holders(of: record)) { holder in
                    holderRow(holder)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Object").font(.caption.bold())
                LabeledContent("Kind", value: record.kind.displayName)
                LabeledContent("Device", value: "\(record.object.deviceID)")
                LabeledContent("Inode", value: "\(record.object.inode)")
                if let bytes = record.sizeBytes {
                    LabeledContent("Observed Size",
                                   value: FileSize.string(bytes))
                }
                if record.isDeletedButOpen {
                    LabeledContent("Directory Entry", value: "Removed while still open")
                    Text("The object no longer has a directory link, and the processes below still hold it open.")
                        .font(.caption).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 120))
            .font(.caption)
        }
        .padding(.top, 4)
        .padding(.leading, 28)
    }

    private func holderRow(_ holder: OpenFilesPresentation.Holder) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(holder.processName).font(.caption.bold())
                Text("PID \(holder.processIdentity.pid, format: .number.grouping(.never))")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                Text("FD \(holder.descriptor.descriptor, format: .number.grouping(.never))")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let component = holder.component {
                Text(component).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            switch holder.access {
            case let .known(mode, confidence):
                Text("\(mode.openedDescription) · \(confidence.level.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
            case let .absent(absence):
                Text(absence.explanation).font(.caption).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Absences and context

    /// Processes that produced no reading. Never shown as zero files: a refusal and an empty
    /// answer are different facts, and only one of them is about the application.
    @ViewBuilder
    private func absences(_ model: OpenFilesPresentation) -> some View {
        if !model.absentReadings.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Not Inspected").font(.headline)
                    ForEach(model.absentReadings) { reading in
                        if let absence = reading.descriptors.absence {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(reading.processName).font(.caption.bold())
                                    Text("PID \(reading.process.pid, format: .number.grouping(.never))").font(.caption)
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                                if let component = reading.component {
                                    Text(component).font(.caption.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1).truncationMode(.middle)
                                }
                                AbsenceLabel(absence: absence).font(.caption)
                            }
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    /// What this pane does and does not look at.
    ///
    /// Closed by default and quiet: it is not a warning, it is the answer to "why is there
    /// nothing here about X". The unanswered features come first because those are the ones
    /// somebody is looking for; a blank is ambiguous and this is what makes it not.
    private func capabilities(_ model: OpenFilesPresentation) -> some View {
        let capability = model.capability
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(capability.features) { feature in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: feature.state.symbol).foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(feature.name).font(.caption.bold())
                            Text(feature.state.label).font(.caption).foregroundStyle(.secondary)
                            if let count = feature.observedCount {
                                Text("· \(count)").font(.caption).monospacedDigit()
                                    .foregroundStyle(.tertiary)
                            }
                            if let destination = feature.destination, let show,
                               (feature.observedCount ?? 0) > 0 {
                                Button(destination.invitation) { show(InspectionSection(destination)) }
                                    .buttonStyle(.link).font(.caption)
                            }
                        }
                        Text(feature.explanation).font(.caption).foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Text("What Is Inspected").font(.headline)
                let pending = capability.unobserved.count
                if pending > 0 {
                    Text("\(pending) not inspected here").font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
    }

    private func context(_ model: OpenFilesPresentation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let notice = model.socketNotice {
                HStack(spacing: 6) {
                    Image(systemName: "network").foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(notice)
                    if let destination = model.socketDestination, let show {
                        Button(destination.invitation) { show(InspectionSection(destination)) }
                            .buttonStyle(.link)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            if let notice = model.volatileNotice {
                contextLine(notice, symbol: "clock.arrow.circlepath")
            }
            if let notice = model.unnamedNotice {
                contextLine(notice, symbol: "questionmark.circle")
            }
            Text(model.samplingExplanation)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Sampled at \(model.snapshot.completedAt.formatted(date: .omitted, time: .standard)).")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func contextLine(_ text: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text)
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}
