import AppKit
import SwiftUI
import QuickLook

/// Every identified component, with what it is, what it is for, and what it belongs to.
///
/// This is the difference between a file listing and an explanation. The list is of components
/// rather than of files: a framework appears once whatever it holds inside it, nested components
/// sit under their parent, and each row says what the thing is *for* — helper, login item,
/// extension, embedded framework — rather than only what it is called.
///
/// Selecting a row fills the detail beside it and, because component ids are bundle-relative
/// paths, the same selection means the same thing in the file tree, the diagram and the Mach-O
/// analysis.
struct BundleExplorerView: View {
    @Environment(ApplicationStore.self) private var store
    let anatomy: BundleAnatomy
    @Binding var selectedNodeID: String?
    /// Takes the reader to another section of the inspector.
    var show: (InspectionSection) -> Void = { _ in }
    /// Holds the dependency analysis, loaded on demand so a reader who never opens this
    /// section never pays for it.
    var session: BundleSession?
    /// The file tree, for the selected component's own contents.
    var report: AnatomyReport?

    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var detailTab: DetailTab = .overview
    @State private var previewURL: URL?
    /// Digests the reader asked for, kept per component so switching back does not recompute.
    @State private var digests: [String: BundleContentHash.Digest] = [:]
    @State private var hashing: String?
    @State private var hashFailure: String?

    /// The questions asked of one component, in the order they get asked.
    enum DetailTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case security = "Security"
        case relationships = "Relationships"
        case files = "Files"
        var id: String { rawValue }
    }

    /// What the reader can narrow the list to. Coarse on purpose: the point is to get from
    /// six hundred components to the dozen that answer the question being asked.
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case executables = "Executables"
        case frameworks = "Frameworks"
        case extensions = "Extensions"
        case xpc = "XPC"
        case helpers = "Helpers"
        case privacy = "Privacy"
        var id: String { rawValue }

        func accepts(_ component: BundleComponent) -> Bool {
            switch self {
            case .all: true
            case .executables: [.mainExecutable, .executable].contains(component.type)
            case .frameworks: [.framework, .dynamicLibrary, .staticLibrary].contains(component.type)
            case .extensions: [.appExtension, .plugin].contains(component.type)
            case .xpc: component.type == .xpcService
            case .helpers: [.helperApplication, .loginItem].contains(component.type)
            case .privacy: component.carriesPrivacyManifest
            }
        }
    }

    /// The tree, with nested components under their parent.
    ///
    /// Search flattens it deliberately: somebody typing "sparkle" wants every match, not the
    /// subset that happens to sit at the top level.
    private struct Row: Identifiable {
        let component: BundleComponent
        let children: [Row]?
        var id: String { component.id }
    }

    private var rows: [Row] {
        guard search.isEmpty, filter == .all else {
            return anatomy.components
                .filter { filter.accepts($0) && matches($0) }
                .sorted { ordering($0) < ordering($1) }
                .map { Row(component: $0, children: nil) }
        }
        func build(parent: String?) -> [Row] {
            anatomy.components
                .filter { $0.parentID == parent }
                .sorted { ordering($0) < ordering($1) }
                .map { component in
                    let children = build(parent: component.id)
                    return Row(component: component, children: children.isEmpty ? nil : children)
                }
        }
        return build(parent: nil)
    }

    /// Presentation order: by type first, then largest first inside a type.
    private func ordering(_ component: BundleComponent) -> String {
        let rank = BundleComponentType.presentationOrder.firstIndex(of: component.type) ?? 99
        let size = String(format: "%016d", Int64.max - component.bytes)
        return String(format: "%02d", rank) + size + component.name
    }

    private func matches(_ component: BundleComponent) -> Bool {
        guard !search.isEmpty else { return true }
        return component.name.localizedCaseInsensitiveContains(search)
            || component.id.localizedCaseInsensitiveContains(search)
            || component.type.rawValue.localizedCaseInsensitiveContains(search)
            || component.role.rawValue.localizedCaseInsensitiveContains(search)
            || (component.bundleIdentifier?.localizedCaseInsensitiveContains(search) ?? false)
    }

    private var selected: BundleComponent? {
        selectedNodeID.flatMap { anatomy.component(id: $0) }
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                controls
                Divider()
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Components", systemImage: "shippingbox")
                    } description: {
                        Text(anatomy.components.isEmpty
                             ? "No executable components were identified in this bundle. Its files are listed under Contents."
                             : "No component matches the current search and filter.")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $selectedNodeID) {
                        OutlineGroup(rows, children: \.children) { row in
                            componentRow(row.component).tag(row.component.id)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(minWidth: 340, idealWidth: 460)
            detail
                .frame(minWidth: 300, idealWidth: 380)
        }
        .task(id: anatomy.url) {
            guard let session, let report else { return }
            await session.loadDependencies(entry: anatomy.url,
                                           components: (report.root.children ?? []).flatMap(\.components))
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Text("Components").font(.headline)
                Text("\(anatomy.components.count)").foregroundStyle(.secondary)
                Spacer(minLength: 8)
                TextField("Search name, path, type or identifier", text: $search)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
            }
            // Seven segments do not fit beside a detail pane, and a clipped segmented control
            // hides the filters at both ends. A menu says the same thing in one control's width.
            HStack {
                ViewThatFits(in: .horizontal) {
                    Picker("Filter", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .fixedSize(horizontal: true, vertical: false)
                    Picker("Filter", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu).labelsHidden()
                    .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    private func componentRow(_ component: BundleComponent) -> some View {
        HStack(spacing: 10) {
            Image(systemName: component.type.symbol).foregroundStyle(.secondary)
                .frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(component.name).lineLimit(1)
                HStack(spacing: 6) {
                    Text(component.role.rawValue).foregroundStyle(.secondary)
                    if let point = component.extensionPointName {
                        Text("· \(point)").foregroundStyle(.secondary)
                    }
                    if component.carriesPrivacyManifest {
                        Image(systemName: "hand.raised").foregroundStyle(.secondary)
                            .accessibilityLabel("Ships a privacy manifest")
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            if !component.architectures.isEmpty {
                Text(component.architectures.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(FileSize.string(component.bytes))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 75, alignment: .trailing)
        }
        .padding(.vertical, 3)
        .help(component.id)
        .contextMenu {
            // The same component seen as part of the application: what it links to, who signed
            // it, what it shares and what it leaves behind.
            Button("Show in Anatomy") { store.showInAnatomy(.component(component.id)) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([component.url]) }
            Button("Copy Relative Path") { copy(component.id) }
            if let identifier = component.bundleIdentifier {
                Button("Copy Bundle Identifier") { copy(identifier) }
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let component = selected {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(component.name, systemImage: component.type.symbol).font(.headline)
                    Text(component.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Picker("Detail", selection: $detailTab) {
                        ForEach(DetailTab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch detailTab {
                        case .overview:
                            overview(component)
                            Divider()
                            actions(component)
                        case .security:
                            security(component)
                        case .relationships:
                            relationships(component)
                        case .files:
                            files(component)
                        }
                    }
                    .font(.callout)
                    .labeledContentStyle(InspectionFieldStyle(labelWidth: 120))
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .quickLookPreview($previewURL)
        } else {
            ContentUnavailableView {
                Label("Select a Component", systemImage: "square.stack.3d.up")
            } description: {
                Text("Every framework, service, extension and helper this bundle ships, with what it is for and what it belongs to.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func overview(_ component: BundleComponent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Type", value: component.type.rawValue)
            LabeledContent("Role") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.role.rawValue)
                    Text(component.role.explanation).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let identifier = component.bundleIdentifier {
                LabeledContent("Bundle ID") { Text(identifier).textSelection(.enabled) }
            }
            if let version = component.version { LabeledContent("Version", value: version) }
            if let executable = component.executableName {
                LabeledContent("Executable", value: executable)
            }
            if let point = component.extensionPoint {
                LabeledContent("Extension Point") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(component.extensionPointName ?? "Unrecognized extension point")
                        Text(point).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            LabeledContent("Size", value: FileSize.string(component.bytes))
            if !component.architectures.isEmpty {
                LabeledContent("Architecture", value: component.architectures.joined(separator: ", "))
            }
            if let declared = component.declaredMinimumSystem {
                LabeledContent("Minimum macOS", value: declared)
            }
            if let built = component.builtMinimumSystem {
                LabeledContent("Built For", value: "macOS \(built)")
            }
            LabeledContent("Privacy Manifest", value: component.carriesPrivacyManifest ? "Present" : "Not found")
            LabeledContent("Location", value: component.location.isEmpty ? "Bundle root" : component.location)
            LabeledContent("Modified", value: component.modifiedAt?.formatted() ?? "Not available")
        }
    }

    /// The component's own signature, which is not the application's.
    ///
    /// A framework inside an app has its own identity, its own team and its own verdict, and an
    /// application can verify perfectly while something it ships does not. Where the signature
    /// has not been read the rows say so: not looked at and not signed are different answers.
    @ViewBuilder
    private func security(_ component: BundleComponent) -> some View {
        if let signing = component.signing {
            LabeledContent("Code Signature", value: signing.presence.rawValue)
            LabeledContent("Signing Identifier", value: signing.identifier ?? "None")
            LabeledContent("Team Identifier") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(signing.teamID ?? "None")
                    if let team = signing.teamID, let application = anatomy.identity.teamIdentifier {
                        Text(team == application
                             ? "Same team as \(anatomy.identity.name)"
                             : "Different team from \(anatomy.identity.name) (\(application))")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            LabeledContent("Distribution", value: signing.distribution.rawValue)
            LabeledContent("Hardened Runtime", value: signing.hasHardenedRuntime ? "Yes" : "Not declared")
            LabeledContent("Sandboxed", value: signing.isSandboxed ? "Yes" : "Not declared")
            LabeledContent("Entitlements", value: signing.entitlementCount == 0
                           ? "None" : "\(signing.entitlementCount) keys")
            Text("Read from this component's own signature. The Code Signature inspector shows the certificate chain and the full entitlement list.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            contentHash(component)
            HStack(spacing: 8) {
                Button(InspectionDestination.security.invitation, systemImage: "signature") { show(.security) }
                Button("Entitlements", systemImage: "gearshape.2") { show(.entitlements) }
            }
            .buttonStyle(.bordered).controlSize(.small)
        } else {
            ContentUnavailableView {
                Label("Signature Not Read", systemImage: "signature")
            } description: {
                Text("This component's signature was not among the ones read for the bundle summary. That is a budget, not a finding: it does not mean the component is unsigned. The Code Signature inspector reads every component.")
            } actions: {
                Button(InspectionDestination.security.invitation) { show(.security) }
            }
            Divider()
            contentHash(component)
        }
    }

    /// SHA-256 of everything the component contains, computed only when asked for.
    ///
    /// The value a person wants when filing a bug, checking a build is reproducible, or proving
    /// that two copies really are the same thing. It is never computed as part of the
    /// inspection: hashing a 573 MB application to answer a question nobody asked is the cost
    /// that would make this feature unusable.
    @ViewBuilder
    private func contentHash(_ component: BundleComponent) -> some View {
        Text("Content Digest").font(.headline)
        if let digest = digests[component.id] {
            LabeledContent("SHA-256") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(digest.hex).font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(digest.fileCount.formatted()) file\(digest.fileCount == 1 ? "" : "s") · "
                         + FileSize.string(digest.bytes)
                         + (digest.isPartial ? " · partial: a limit stopped the walk" : ""))
                        .font(.caption).foregroundStyle(digest.isPartial ? .primary : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(component.url.hasDirectoryPath
                 ? "Computed over every file inside, by sorted relative path, so moving a file changes the result as much as editing one. Symbolic links contribute their target rather than being followed."
                 : "Computed over the file's bytes.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Copy Digest", systemImage: "doc.on.doc") { copy(digest.hex) }
                .buttonStyle(.bordered).controlSize(.small)
        } else if hashing == component.id {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Hashing…").foregroundStyle(.secondary)
                Button("Cancel") { hashing = nil }.buttonStyle(.bordered).controlSize(.small)
            }
        } else {
            Text("Not computed. Hashing is never part of the inspection; it runs when you ask for it.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let hashFailure {
                Text(hashFailure).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Compute SHA-256", systemImage: "number") { hash(component) }
                .buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func hash(_ component: BundleComponent) {
        hashing = component.id
        hashFailure = nil
        let url = component.url
        let id = component.id
        Task {
            let worker = Task.detached(priority: .userInitiated) {
                Result { try BundleContentHash.component(at: url) }
            }
            let outcome = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard hashing == id else { return }
            switch outcome {
            case let .success(digest): digests[id] = digest
            case let .failure(error):
                if !(error is CancellationError) { hashFailure = error.localizedDescription }
            }
            hashing = nil
        }
    }

    /// What the component contains, as files.
    private func files(_ component: BundleComponent) -> some View {
        let node = report.flatMap { find($0.root, id: component.id) }
        return VStack(alignment: .leading, spacing: 10) {
            if let node, let children = node.children, !children.isEmpty {
                Text("\(count(node)) files · \(FileSize.string(node.bytes))")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(children.prefix(200)) { child in
                    HStack(spacing: 10) {
                        Image(systemName: child.kind.symbol).foregroundStyle(.secondary)
                            .frame(width: 18).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(child.url.lastPathComponent).lineLimit(1)
                            Text(child.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? child.kind.rawValue)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(FileSize.string(child.bytes))
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                    .onTapGesture(count: 2) { if child.children == nil { previewURL = child.url } }
                    .accessibilityElement(children: .combine)
                }
                if children.count > 200 {
                    Text("and \(children.count - 200) more — the full tree is under Contents")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Quick Look", systemImage: "eye") { previewURL = component.url }
                    .buttonStyle(.bordered).controlSize(.small).padding(.top, 4)
            } else if node != nil {
                LabeledContent("File", value: component.name)
                LabeledContent("Size", value: FileSize.string(component.bytes))
                LabeledContent("Modified", value: component.modifiedAt?.formatted() ?? "Not available")
                Button("Quick Look", systemImage: "eye") { previewURL = component.url }
                    .buttonStyle(.bordered).controlSize(.small).padding(.top, 4)
            } else {
                Text("The file tree for this component is not available.").foregroundStyle(.secondary)
            }
        }
    }

    private func find(_ node: AnatomyNode, id: String) -> AnatomyNode? {
        if node.id == id { return node }
        for child in node.children ?? [] { if let found = find(child, id: id) { return found } }
        return nil
    }

    private func count(_ node: AnatomyNode) -> Int {
        node.children.map { $0.reduce(0) { $0 + count($1) } } ?? 1
    }

    @ViewBuilder
    private func relationships(_ component: BundleComponent) -> some View {
        Text("Relationships").font(.headline)
        let children = anatomy.children(of: component)
        LabeledContent("Parent", value: component.parentID ?? anatomy.identity.name)
        if !children.isEmpty {
            LabeledContent("Contains", value: "\(children.count) component\(children.count == 1 ? "" : "s")")
            ForEach(children.prefix(8)) { child in
                Text("• \(child.name) — \(child.role.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if children.count > 8 {
                Text("and \(children.count - 8) more").font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(anatomy.relationships(for: component.id).filter { $0.source == component.id }) { relationship in
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(relationship.kind.rawValue, value: relationship.target)
                // Evidence rather than a verdict: the reader has to be able to disagree.
                ForEach(Array(relationship.evidence.enumerated()), id: \.offset) { _, piece in
                    Text("• \(piece)").font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Divider()
        usedBy(component)
    }

    /// Which of the application's own binaries name this one in a load command.
    ///
    /// Containment says a framework is shipped; this says whether anything actually loads it.
    /// They are different facts, and an app can ship a framework nothing links — which is
    /// exactly the kind of thing a reader opens an inspector to find out.
    @ViewBuilder
    private func usedBy(_ component: BundleComponent) -> some View {
        Text("Linkage").font(.headline)
        if let analysis = session?.dependencies {
            // The component is a bundle; the linkable thing is the binary inside it, so the
            // match is by path prefix rather than by identity.
            let owned = analysis.nodes.filter { node in
                guard let id = node.componentID else { return false }
                return id == component.id || id.hasPrefix(component.id + "/")
            }
            let loaders = owned.flatMap { analysis.usedBy($0.id) }
            var seen = Set<String>()
            let unique = loaders.filter { seen.insert($0.id).inserted }
            if owned.isEmpty {
                Text("No Mach-O binary was found for this component, so nothing links it by name.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if unique.isEmpty {
                Text("No binary in this application names it in a load command. It may still be loaded at run time by path, or by something outside the application.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                LabeledContent("Used By", value: "\(unique.count) binar\(unique.count == 1 ? "y" : "ies")")
                ForEach(unique.prefix(12)) { node in
                    Text("• \(node.name)").font(.caption).foregroundStyle(.secondary)
                }
                if unique.count > 12 {
                    Text("and \(unique.count - 12) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            let links = owned.flatMap { analysis.dependencies(of: $0.id) }
            if !links.isEmpty {
                LabeledContent("Links", value: "\(links.count) librar\(links.count == 1 ? "y" : "ies")")
            }
        } else if session?.isLoadingDependencies == true {
            ProgressView("Reading every binary in the bundle…").controlSize(.small)
        } else if let issue = session?.dependencyIssue {
            Text(issue).font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Linkage has not been read for this bundle.").foregroundStyle(.secondary)
        }
    }

    private func actions(_ component: BundleComponent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Actions").font(.headline)
            if !component.architectures.isEmpty {
                Button("Open Mach-O Analysis", systemImage: "cube.transparent") {
                    selectedNodeID = component.id
                    show(.contents)
                }
            }
            Button(InspectionDestination.security.invitation, systemImage: "signature") { show(.security) }
            Button(InspectionDestination.entitlements.invitation, systemImage: "gearshape.2") { show(.entitlements) }
            if component.carriesPrivacyManifest {
                Button(InspectionDestination.privacy.invitation, systemImage: "hand.raised") { show(.privacy) }
            }
            Button("Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([component.url])
            }
        }
        .buttonStyle(.bordered).controlSize(.small)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
