import AppKit
import SwiftUI

extension UninstallAnalyzer.Request {
    /// Built from what the bundle inspection has already read, so choosing Uninstall never
    /// walks the application a second time.
    @MainActor
    static func inspecting(_ application: InstalledApplication, report: AnatomyReport?,
                           signature: CodeSignature?, store: ApplicationStore) -> Self {
        .init(identity: .init(application: application, metadata: report?.metadata, signature: signature,
                              otherApplications: store.otherApplicationIdentities(excluding: application)),
              applicationBytes: report?.root.bytes,
              // The Mach-O components the inspection already found, so a leftover can be
              // recognised as a copy of one of them without walking the bundle again.
              applicationBinaries: (report?.root.components ?? [])
                  .filter { !$0.architectures.isEmpty }.map(\.url))
    }
}

/// What belongs to the selected application beyond its bundle, and why App Anatomy
/// believes so.
///
/// This is the first of the feature's two levels, and it is complete on its own: reading it
/// changes nothing. Removal is the second level, behind Safe Uninstall, where the same
/// evidence is shown again beside every item that would be moved to the Trash.
struct UninstallView: View {
    let application: InstalledApplication
    let report: AnatomyReport?
    let signature: CodeSignature?
    /// Shared with the trailing inspector so one selection triggers one analysis.
    let session: UninstallSession
    @Environment(ApplicationStore.self) private var store
    /// A name resemblance alone is weak evidence, so it is disclosed on request.
    @State private var showsPossibleMatches = false
    @State private var isShowingSkipped = false
    /// Non-nil only while a removal is being considered or carried out.
    @State private var execution: UninstallExecution?
    /// Set when the bundle itself was removed. The library is rescanned on dismissal rather
    /// than immediately, so the report does not disappear out from under the reader.
    @State private var needsLibraryReload = false

    private var request: UninstallAnalyzer.Request {
        .inspecting(application, report: report, signature: signature, store: store)
    }

    private func visibleFiles(_ files: [RelatedFile]) -> [RelatedFile] {
        files.filter { showsPossibleMatches || $0.confidence != .possible }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .task(id: application.id) {
            // ContentView already analyses on selection; only fill a gap left by a failure.
            guard session.report == nil, !session.isScanning else { return }
            await session.scan(request)
        }
        .sheet(isPresented: Binding(get: { execution != nil },
                                    set: { if !$0 { closeRemoval() } })) {
            if let execution {
                SafeUninstallSheet(execution: execution, dismiss: closeRemoval,
                                   didRemoveApplication: { needsLibraryReload = true })
            }
        }
    }

    /// Ends the removal flow, and only then lets the library catch up with what changed.
    private func closeRemoval() {
        execution = nil
        guard needsLibraryReload else { return }
        needsLibraryReload = false
        Task { await store.reload() }
    }

    private var toolbar: some View {
        HStack {
            Text("Uninstall Anatomy").font(.headline)
            if session.isScanning { ProgressView().controlSize(.small) }
            Spacer()
            Toggle("Include Name Matches", isOn: $showsPossibleMatches)
                .toggleStyle(.switch).controlSize(.small)
                .help("Show paths that only resemble the app's name. These are not evidence of ownership.")
            Button("Scan Again", systemImage: "arrow.clockwise") {
                Task { await session.scan(request) }
            }
            .labelStyle(.iconOnly)
            .disabled(session.isScanning)
            Button("Safe Uninstall…", systemImage: "trash") {
                guard let report = session.report else { return }
                execution = UninstallExecution(application: application, report: report, request: request)
            }
            .disabled(session.report == nil || session.isScanning)
            .help("Review what would be moved to the Trash. Nothing is removed until you confirm it.")
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if let failure = session.failure {
            ContentUnavailableView("Analysis Failed", systemImage: "exclamationmark.triangle",
                                   description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = session.report {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    identity(report)
                    footprint(report)
                    if let running = report.running.summary { runningNotice(running) }
                    if report.isIncompleteWithoutPermission {
                        FullDiskAccessNotice(deniedLocations: report.deniedLocations) {
                            Task { await session.scan(request) }
                        }
                    }
                    notice
                    confidenceSummary(report)
                    listing(report)
                    ForEach(report.issues, id: \.self) { issue in
                        Label(issue, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Well-known library locations are searched one level deep, and one level inside each vendor folder, which is how data filed under a company name is found. A folder no name could match is still reported when it holds a copy of one of the application's own binaries — the same build, identified by the binary itself rather than by what it is called. Apple's own private stores are skipped. Sizes are logical bytes, omitted where a folder could not be fully read. Containers and group containers are listed but never opened. Analysed at \(report.analyzedAt.formatted(date: .omitted, time: .shortened)).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("Examining known locations…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Header

    /// What is being analysed, stated where the findings are, so a path in the list can be
    /// read against the bundle it is attributed to.
    private func identity(_ report: UninstallReport) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 14) {
                AppIconView(applicationURL: application.url, size: 48).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(application.name).font(.title3.bold()).lineLimit(1)
                    Text(application.bundleIdentifier ?? "No bundle identifier")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    Text(RelatedFileScanner.displayPath(application.url))
                        .font(.caption.monospaced()).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Self.size(report.application?.bytes)).font(.title3.bold()).monospacedDigit()
                    Text("App Bundle").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            .padding(8)
        }
    }

    // MARK: Footprint

    private func footprint(_ report: UninstallReport) -> some View {
        let footprint = report.footprint
        return GroupBox("Total Footprint") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 28) {
                    total("App Bundle", footprint.applicationBytes, isLowerBound: false)
                    total("Related Data", footprint.relatedBytes,
                          isLowerBound: report.related.hasUnknownSizes)
                    total("Total Footprint", footprint.totalBytes, isLowerBound: footprint.isLowerBound)
                    Spacer(minLength: 0)
                }
                if footprint.slices.count > 1 {
                    Divider()
                    ForEach(footprint.slices) { slice in
                        // A category of nothing but unmeasured items has no floor worth
                        // printing: "≥ Zero KB" reads as a measurement, and is not one.
                        let measurement = slice.isLowerBound
                            ? (slice.bytes == 0 ? "Not measured" : "≥ \(Self.size(slice.bytes))")
                            : Self.size(slice.bytes)
                        HStack(spacing: 12) {
                            Label(slice.category.rawValue, systemImage: slice.category.symbol)
                                .font(.caption).labelStyle(.titleAndIcon)
                                .frame(width: 190, alignment: .leading)
                                .lineLimit(1)
                            ProgressView(value: footprint.fraction(of: slice))
                                .frame(maxWidth: .infinity)
                                .accessibilityHidden(true)
                            Text(measurement)
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 90, alignment: .trailing)
                        }
                        .accessibilityElement(children: .combine)
                        // Spoken from the same values that are drawn, so the bar and the
                        // reading cannot disagree.
                        .accessibilityLabel("\(slice.category.rawValue), \(slice.itemCount) \(slice.itemCount == 1 ? "item" : "items"), \(measurement)")
                    }
                }
                if footprint.isLowerBound {
                    Text("Some sizes could not be read, so these totals are a floor rather than a measurement. Containers are never opened, so their contents are not counted.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func total(_ title: String, _ bytes: Int64?, isLowerBound: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isLowerBound ? "\(title) · At Least" : title)
                .font(.caption).foregroundStyle(.secondary)
            Text(Self.size(bytes)).font(.title3.bold()).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Notices

    /// Stated plainly, without alarm: a running component will write its files back.
    private func runningNotice(_ summary: String) -> some View {
        GroupBox {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "bolt.horizontal.circle").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Running now").font(.callout.weight(.medium))
                    Text("\(summary) Anything running can recreate the files it owns.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }

    private var notice: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "hand.raised").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("Reading this page changes nothing. Safe Uninstall removes only what you tick, moves it to the Trash rather than deleting it, and never ticks a name match for you.")
                }
                Divider()
                // Stated whether or not access has been granted: it is precisely when the
                // inspector *can* read everything that a reader deserves to know what it
                // still refuses to open.
                DisclosureGroup(isExpanded: $isShowingSkipped) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("These hold no other application's files, so looking in them could not help. They stay closed even with Full Disk Access granted.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(RelatedFileScanner.privateAppleStoreSummary, id: \.kind) { group in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(group.kind).font(.caption.weight(.medium))
                                    .frame(width: 150, alignment: .leading)
                                Text(group.folders.joined(separator: ", "))
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "lock.shield").foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("Your contacts, call history, browsing history and home data are never opened.")
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    private func confidenceSummary(_ report: UninstallReport) -> some View {
        GroupBox {
            HStack(alignment: .top, spacing: 28) {
                ForEach(RelatedFile.Confidence.allCases, id: \.self) { confidence in
                    VStack(alignment: .leading, spacing: 4) {
                        Label(confidence.rawValue, systemImage: confidence.symbol)
                            .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                        Text("\(report.count(of: confidence))")
                            .font(.title3.bold()).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
                if !report.sharedComponents.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Shared", systemImage: "person.2")
                            .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                        Text("\(report.sharedComponents.count)")
                            .font(.title3.bold()).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .help("Items another application may also rely on. Keeping them is the safe answer.")
                }
                Spacer(minLength: 0)
            }.padding(8)
        }
    }

    // MARK: Findings

    @ViewBuilder
    private func listing(_ report: UninstallReport) -> some View {
        let background = visibleFiles(report.backgroundComponents)
        let stored = visibleFiles(report.storedData)
        if background.isEmpty && stored.isEmpty && report.application == nil {
            ContentUnavailableView {
                Label("No Related Files Found", systemImage: "folder.badge.questionmark")
            } description: {
                Text(report.related.files.isEmpty
                     ? "Nothing in the searched locations matched this app. Files stored under an unrelated name are not found by this scan."
                     : "Only name-resemblance matches were found. Turn on Include Name Matches to review them.")
            }
            .frame(maxWidth: .infinity)
        } else {
            section("Application", [report.application].compactMap { $0 },
                    note: "The bundle itself. Everything below is what it left elsewhere.")
            section("Background Components", background,
                    note: "Launch agents, daemons and helper tools keep running, or stay installed, after the app itself is removed.")
            section("Stored Data", stored, note: nil)
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ files: [RelatedFile], note: String?) -> some View {
        if !files.isEmpty {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 12) {
                    if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    ForEach(files) { file in
                        RelatedFileRow(file: file)
                        if file.id != files.last?.id { Divider() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
        }
    }

    static func size(_ bytes: Int64?) -> String {
        bytes.map { FileSize.string($0) } ?? "Unknown"
    }
}

/// One finding, with the reasoning behind it available in place.
///
/// The disclosure is the point of the feature: a cleaner tells you a file belongs to an
/// app, and this shows the observations it concluded that from, including the ones that
/// argue against it.
private struct RelatedFileRow: View {
    let file: RelatedFile
    @State private var isExplaining = false
    @Environment(ApplicationStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: file.category.symbol).foregroundStyle(.secondary)
                    .frame(width: 20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(file.category.rawValue) · \(file.isDirectory ? "Folder" : "File")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                badges
                Label(file.confidence.rawValue, systemImage: file.confidence.symbol)
                    .font(.caption).foregroundStyle(.secondary)
                Text(file.bytes.map { FileSize.string($0) } ?? "Size unknown")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .trailing)
            }
            Text(file.reason).font(.callout)
            Text(file.url.path).font(.caption.monospaced()).foregroundStyle(.tertiary)
                .lineLimit(2).truncationMode(.middle)
            if let modified = file.modificationDate {
                Text("Modified \(modified.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Why is this related?", isExpanded: $isExplaining) {
                evidence
            }
            .font(.caption)
            .padding(.top, 2)
        }
        .padding(.vertical, 6)
        .help(file.url.path)
        .contextMenu {
            // The same finding, seen as a chain rather than as a verdict: which entitlement,
            // which group, which container, and how strong each step of that is.
            Button("Show Relationship in Anatomy") { store.showInAnatomy(.file(at: file.url.path)) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.url.path, forType: .string)
            }
        }
    }

    @ViewBuilder
    private var badges: some View {
        if file.isRunning {
            Label("Running", systemImage: "bolt.horizontal.circle")
                .font(.caption).foregroundStyle(.secondary)
                .help("A process is running from this path right now.")
        }
        if file.isShared {
            Label("Shared", systemImage: "person.2")
                .font(.caption).foregroundStyle(.secondary)
                .help("Another application may also rely on this.")
        }
        if file.requiresPrivileges {
            Label("Admin", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
                .help("Changing this would need administrator rights.")
        }
    }

    private var evidence: some View { EvidenceList(file: file) }
}
