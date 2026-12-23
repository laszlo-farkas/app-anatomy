import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// What this application is made of, answered in one screen.
///
/// The order is the order the question gets asked: what is it, where is it, what is it built
/// from, what does it offer macOS, and what is worth knowing about the result. Structure comes
/// before integrations because "how much of this is code" is the question people open an
/// inspector with; observations come last because they only make sense once the reader knows
/// what they are looking at.
///
/// Every row is something the inspection established. Where an answer is not available the row
/// says so — "Not declared", "Not identified" — rather than showing a zero that reads like a
/// measurement.
struct BundleView: View {
    @Environment(ApplicationStore.self) private var store
    @Environment(\.updateMonitorLifecycle) private var monitorOwner
    let application: InstalledApplication?
    let report: AnatomyReport
    let signature: CodeSignature?
    let session: BundleSession
    /// Takes the reader to another section of the inspector.
    var show: (InspectionSection) -> Void = { _ in }
    var downloaded = false
    var downloadedAnatomy: BundleAnatomy? = nil
    var downloadedPropertyList: BundlePropertyList? = nil
    var downloadedSignature: CodeSignatureAnatomy? = nil
    private var displayedAnatomy: BundleAnatomy? { downloaded ? downloadedAnatomy : session.anatomy }

    @State private var isShowingPropertyList = false
    @State private var isShowingComparison = false
    @State private var isExportingJSON = false
    @State private var isExportingMarkdown = false
    @State private var hoveredSlice: String?
    @State private var isSizeExpanded = true

    private func honourPendingComparison() {
        guard !downloaded, store.pendingComparison == .bundles else { return }
        store.pendingComparison = nil
        isShowingComparison = true
    }

    var body: some View {
        ScrollView {
            if let anatomy = displayedAnatomy {
                VStack(alignment: .leading, spacing: 18) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 18) {
                            identity(anatomy).frame(maxWidth: .infinity)
                            location(anatomy).frame(maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            identity(anatomy)
                            location(anatomy)
                        }
                    }
                    // Never read a detached archive member's synthetic path
                    // or borrow metadata from another selected application.
                    if let subject = BundleDownloadProvenance.Subject.installed(
                        application?.url, report: report.root.url, analysis: anatomy.url,
                        downloaded: downloaded, inspectionDate: report.inspectedAt) {
                        let provenance = InstalledBundleProvenanceView(subject: subject,
                            declaredID: anatomy.identity.bundleIdentifier, signature: signature)
                        provenance.id(provenance.selectionID)
                        let monitorSelection = UpdateMonitorSession.Selection(subject: subject,
                            declaredID: anatomy.identity.bundleIdentifier, version: anatomy.identity.version,
                            build: anatomy.identity.build, signature: signature)
                        if let monitorOwner {
                            ScheduledUpdateMonitorView(selection: monitorSelection, owner: monitorOwner)
                                .id(provenance.selectionID)
                        } else {
                            Label("Local update monitoring unavailable", systemImage:"exclamationmark.shield")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    structure(anatomy)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 18) {
                            integrations(anatomy).frame(maxWidth: .infinity)
                            security(anatomy).frame(maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 18) {
                            integrations(anatomy)
                            security(anatomy)
                        }
                    }
                    sizes(anatomy)
                    if !anatomy.deployment.isEmpty { compatibility(anatomy) }
                    if !anatomy.runtimes.isEmpty { technology(anatomy) }
                    if !anatomy.duplicates.isEmpty { duplicates(anatomy) }
                    if !anatomy.scripts.isEmpty { scripts(anatomy) }
                    observations(anatomy)
                    declarations(anatomy)
                }
                .padding(20)
            } else if !downloaded && (session.isAnalyzing || report.root.children == nil) {
                ProgressView("Explaining the bundle…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingPropertyList) {
            BundlePropertyListView(url: application?.url ?? report.root.url,
                                   name: application?.url.lastPathComponent ?? report.root.url.lastPathComponent,
                                   session: session, dismiss: { isShowingPropertyList = false },
                                   downloadedList: downloadedPropertyList, downloaded: downloaded)
                .frame(width: 820, height: 680)
        }
        // Asked for from the toolbar, run here, because this is the pane that already knows how
        // to compare two bundles. Honoured on appear as well as on change: the toolbar switches
        // to this section and asks in the same breath, so this view is usually created after the
        // request already exists and would never see it change.
        .onAppear { honourPendingComparison() }
        .onChange(of: store.pendingComparison) { _, _ in honourPendingComparison() }
        .sheet(isPresented: $isShowingComparison) {
            if let anatomy = displayedAnatomy {
                BundleComparisonView(anatomy: anatomy, dismiss: { isShowingComparison = false })
                    .frame(width: 900, height: 720)
            }
        }
        .fileExporter(isPresented: $isExportingMarkdown,
                      document: TextDocument(text: session.anatomy.map(BundleExport.markdown) ?? ""),
                      contentType: .plainText,
                      defaultFilename: "\(application?.url.deletingPathExtension().lastPathComponent ?? "Downloaded") bundle") { _ in }
        .fileExporter(isPresented: $isExportingJSON,
                      document: TextDocument(text: session.anatomy.flatMap { try? BundleExport.json($0) } ?? ""),
                      contentType: .json,
                      defaultFilename: "\(application?.url.deletingPathExtension().lastPathComponent ?? "Downloaded") bundle") { _ in }
        .task(id: "\(report.inspectedAt.timeIntervalSince1970):\(signature?.inspectedAt.timeIntervalSince1970 ?? 0)") {
            if !downloaded { await session.analyze(report: report, signature: signature) }
        }
    }

    // MARK: Identity

    private func identity(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Identity") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Type") {
                    Label(anatomy.kind.rawValue, systemImage: anatomy.kind.symbol).labelStyle(.titleAndIcon)
                }
                LabeledContent("Bundle Identifier", value: anatomy.identity.bundleIdentifier ?? "Not declared")
                LabeledContent("Bundle Name", value: anatomy.identity.displayName ?? anatomy.identity.name)
                // Marketing version and build are two different things and are never merged.
                LabeledContent("Version", value: anatomy.identity.version ?? "Not declared")
                LabeledContent("Build", value: anatomy.identity.build ?? "Not declared")
                LabeledContent("Executable", value: anatomy.metadata?.executable ?? "Not declared")
                LabeledContent("Minimum macOS", value: anatomy.metadata?.minimumSystemVersion ?? "Not declared")
                LabeledContent("Bundle Size",
                               value: FileSize.string(anatomy.totalBytes))
                LabeledContent("Components", value: "\(anatomy.components.count)")
                if anatomy.identity.identifierAgreement != .unknown {
                    LabeledContent("Signing Identifier") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(anatomy.identity.signingIdentifier ?? "Unknown").textSelection(.enabled)
                            Text(anatomy.identity.identifierAgreement == .match
                                 ? "Matches the declared bundle identifier"
                                 : "Differs from the declared bundle identifier")
                                .font(.caption)
                                .foregroundStyle(anatomy.identity.identifierAgreement == .match ? .secondary : .primary)
                        }
                    }
                }
                if anatomy.metadata?.launchBehavior != .normal, let behavior = anatomy.metadata?.launchBehavior {
                    LabeledContent("Application Type") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(behavior.rawValue)
                            Text(behavior.explanation).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if anatomy.health != .complete {
                    LabeledContent("Bundle Health") {
                        Label(anatomy.health.rawValue, systemImage: "exclamationmark.triangle")
                            .labelStyle(.titleAndIcon)
                    }
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func location(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Location") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent(downloaded ? "Archive member" : "Path") {
                    Text(downloaded ? String(anatomy.url.path.drop(while: { $0 == "/" })) : anatomy.url.path).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Bundle Root", value: anatomy.url.lastPathComponent)
                if let package = BundleKind.packageTypeName(anatomy.identity.packageType) {
                    LabeledContent("Package Type") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(package)
                            Text("CFBundlePackageType: \(anatomy.identity.packageType ?? "—")")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                if let region = anatomy.metadata?.developmentRegion {
                    LabeledContent("Development Region", value: region)
                }
                LabeledContent("Application Icon") {
                    HStack(alignment: .top, spacing: 10) {
                        // Drawn from the file the bundle ships, not from the system's cached
                        // rendering — the two can disagree, and only one of them is the bundle.
                        if !downloaded, let iconPath = anatomy.iconPath,
                           let image = NSImage(contentsOf: anatomy.url.appendingPathComponent(iconPath)) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                                .frame(width: 40, height: 40)
                                .accessibilityLabel("Icon shipped in this bundle")
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(anatomy.metadata?.iconName ?? "Not declared")
                            if let iconPath = anatomy.iconPath {
                                Text(iconPath).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            } else if anatomy.metadata?.iconName != nil {
                                Text("The declared icon was not found in this bundle.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                if let creator = anatomy.metadata?.creatorCode, !creator.isEmpty {
                    LabeledContent("Creator Code") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(creator).font(.callout.monospaced())
                            Text("CFBundleSignature, a leftover from classic Mac OS. macOS ignores it.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if !downloaded {
                HStack(spacing: 10) {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([anatomy.url])
                    }
                    Button("Show Package Contents", systemImage: "shippingbox") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: anatomy.url.path)
                    }
                }
                .buttonStyle(.bordered).controlSize(.small).padding(.top, 2)
                }
                HStack(spacing: 10) {
                    Button("Copy Path") { copy(downloaded ? String(anatomy.url.path.drop(while: { $0 == "/" })) : anatomy.url.path) }
                    Button("Copy Bundle Identifier") { copy(anatomy.identity.bundleIdentifier ?? "") }
                        .disabled(anatomy.identity.bundleIdentifier == nil)
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Structure

    private func structure(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Structure") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(anatomy.structure) { group in
                    structureRow(title: group.type.plural, symbol: group.type.symbol,
                                 bytes: group.bytes, count: group.count, nested: group.hasNested)
                }
                if anatomy.resources.fileCount > 0 {
                    structureRow(title: "Resources", symbol: "photo.on.rectangle",
                                 bytes: anatomy.resources.totalBytes,
                                 count: anatomy.resources.fileCount, countLabel: "files")
                }
                if anatomy.structure.isEmpty && anatomy.resources.fileCount == 0 {
                    Text("No components were identified in this bundle.").foregroundStyle(.secondary)
                }
                Divider()
                HStack(spacing: 10) {
                    Button("Explore Bundle", systemImage: "list.bullet.indent") { show(.components) }
                        .buttonStyle(.borderedProminent)
                    Button("Bundle Contents", systemImage: "folder") { show(.contents) }
                    Button("Anatomy Diagram", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                        show(.anatomy)
                    }
                }
                .controlSize(.small)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func structureRow(title: String, symbol: String, bytes: Int64,
                              count: Int, countLabel: String? = nil, nested: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            Text(title)
            if nested {
                // Otherwise the size beside the count looks wrong: it covers the outermost
                // components only, because the nested ones are already inside them.
                Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.tertiary)
                    .help("Some of these sit inside another component. The size covers the outermost ones only, so nothing is counted twice.")
            }
            Spacer(minLength: 8)
            // "Zero KB" beside a count of six reads as "these are empty". They are not empty;
            // they sit inside another component whose size already covers them.
            Text(bytes == 0 && nested ? "Inside others"
                 : FileSize.string(bytes))
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 90, alignment: .trailing)
            Text(countLabel.map { "\(count.formatted()) \($0)" } ?? count.formatted())
                .monospacedDigit().frame(width: 90, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Integrations

    private func integrations(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Integrations") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("URL Schemes") {
                    if anatomy.urlSchemes.isEmpty {
                        Text("None declared").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(anatomy.urlSchemes.count)")
                            Text(anatomy.urlSchemes.prefix(6).map { "\($0)://" }.joined(separator: "  ")
                                 + (anatomy.urlSchemes.count > 6 ? "  and \(anatomy.urlSchemes.count - 6) more" : ""))
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                LabeledContent("Document Types", value: (anatomy.metadata?.documentTypes.count).map(String.init) ?? "0")
                LabeledContent("Exported Types", value: (anatomy.metadata?.exportedTypes.count).map(String.init) ?? "0")
                LabeledContent("Imported Types", value: (anatomy.metadata?.importedTypes.count).map(String.init) ?? "0")
                LabeledContent("File Types") {
                    if anatomy.fileExtensions.isEmpty {
                        Text("None declared").foregroundStyle(.secondary)
                    } else {
                        Text(anatomy.fileExtensions.prefix(10).map { ".\($0)" }.joined(separator: ", ")
                             + (anatomy.fileExtensions.count > 10 ? " and \(anatomy.fileExtensions.count - 10) more" : ""))
                            .font(.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
                    }
                }
                LabeledContent("Localizations") {
                    if anatomy.resources.localizations.isEmpty {
                        Text("None found").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(anatomy.resources.languageCount) language\(anatomy.resources.languageCount == 1 ? "" : "s")")
                            Text(anatomy.resources.localizations.prefix(8).map(\.displayName).joined(separator: ", ")
                                 + (anatomy.resources.localizations.count > 8 ? ", and \(anatomy.resources.localizations.count - 8) more" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                LabeledContent("Privacy Manifests") {
                    HStack(spacing: 8) {
                        Text("\(anatomy.privacyManifestCount)")
                        if anatomy.privacyManifestCount > 0 {
                            Button(InspectionDestination.privacy.invitation) { show(.privacy) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func security(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Security") {
            VStack(alignment: .leading, spacing: 12) {
                if let signature {
                    LabeledContent("Code Signed", value: signature.presence.rawValue)
                    LabeledContent("Validation", value: signature.validation.rawValue)
                    LabeledContent("Distribution", value: signature.distribution.rawValue)
                    LabeledContent("Team Identifier", value: signature.teamID ?? "None")
                    LabeledContent("Hardened Runtime", value: signature.hardenedRuntime.rawValue)
                    LabeledContent("Sandboxed", value: signature.sandbox.rawValue)
                    LabeledContent("Entitlements", value: signature.entitlements.isEmpty
                                   ? "None" : "\(signature.entitlements.count) keys")
                    Text(signature.distribution.explanation)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if downloaded, let seal = downloadedSignature {
                    LabeledContent("Signature", value: seal.statusLabel)
                    LabeledContent("Signature Type", value: seal.signatureType.rawValue)
                    LabeledContent("Team Identifier", value: seal.teamIdentifier ?? "None")
                    LabeledContent("Hardened Runtime", value: seal.hardenedRuntime.rawValue)
                    LabeledContent("Sandboxed", value: seal.sandbox.rawValue)
                    LabeledContent("Entitlements", value: "\(seal.entitlements.count) keys")
                    Text("Local checks on the downloaded bundle. Notarization, online trust and installed state are unavailable.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if downloaded {
                    Text("Local signature evidence unavailable for this downloaded copy.").foregroundStyle(.secondary)
                } else {
                    Text("The signature has not been read yet. This section covers the outer bundle only; each embedded component has its own signature, shown in the Code Signature inspector.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Architectures", value: anatomy.allArchitectures.isEmpty
                               ? "Not identified" : anatomy.allArchitectures.joined(separator: ", "))
                HStack(spacing: 10) {
                    Button("Code Signature", systemImage: "signature") { show(.security) }
                    Button("Entitlements", systemImage: "gearshape.2") { show(.entitlements) }
                }
                .buttonStyle(.bordered).controlSize(.small).padding(.top, 2)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Size

    private func sizes(_ anatomy: BundleAnatomy) -> some View {
        // Open by default: where the megabytes went is one of the things people open a bundle
        // inspector to find out, and it should not be behind a click.
        DisclosureGroup(isExpanded: $isSizeExpanded) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Breakdown").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    // Drawn to scale for the glance, listed for everything else: a rectangle
                    // cannot be copied into a bug report and a two-pixel sliver cannot be read.
                    BundleSizeTreemap(
                        items: anatomy.sizeBreakdown.map {
                            .init(id: $0.title, title: $0.title, bytes: $0.bytes, symbol: nil)
                        },
                        highlighted: hoveredSlice)
                        .frame(height: 180)
                        .padding(.bottom, 4)
                    ForEach(anatomy.sizeBreakdown) { slice in
                        sizeRow(slice.title, bytes: slice.bytes, total: anatomy.totalBytes)
                            .onHover { hoveredSlice = $0 ? slice.title : nil }
                    }
                }
                let largest = anatomy.largestComponents()
                if !largest.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Largest Components").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(largest) { component in
                            sizeRow(component.name, bytes: component.bytes, total: anatomy.totalBytes,
                                    symbol: component.type.symbol)
                        }
                    }
                }
                if !anatomy.resources.categories.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Resources").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(anatomy.resources.categories) { summary in
                            sizeRow("\(summary.category.rawValue)  ·  \(summary.fileCount.formatted()) files",
                                    bytes: summary.bytes, total: anatomy.totalBytes,
                                    symbol: summary.category.symbol)
                        }
                    }
                }
            }
            .font(.callout).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Size · \(FileSize.string(anatomy.totalBytes))")
        }
    }

    /// One measured row with a proportion bar. The bar is scaled to the whole bundle, so two
    /// rows in different sections can still be compared against each other.
    private func sizeRow(_ title: String, bytes: Int64, total: Int64, symbol: String? = nil) -> some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 8)
            GeometryReader { geometry in
                let fraction = total > 0 ? min(1, Double(bytes) / Double(total)) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.tint).frame(width: max(2, geometry.size.width * fraction))
                }
            }
            .frame(width: 120, height: 6)
            .accessibilityHidden(true)
            Text(FileSize.string(bytes))
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 80, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Compatibility

    private func compatibility(_ anatomy: BundleAnatomy) -> some View {
        DisclosureGroup("Compatibility") {
            VStack(alignment: .leading, spacing: 12) {
                if let effective = anatomy.effectiveMinimumSystem {
                    LabeledContent("Effective Minimum") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("macOS \(effective)")
                            Text("The highest minimum any inspected part of the bundle requires. Launch Services enforces the application's own declaration.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Divider()
                Text("Deployment").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(anatomy.deployment.prefix(12)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(entry.component).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(entry.declared.map { "Declared macOS \($0)" } ?? "Not declared")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(entry.built.map { "Built for macOS \($0)" } ?? "")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(width: 150, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                if anatomy.deployment.count > 12 {
                    Text("and \(anatomy.deployment.count - 12) more").font(.caption).foregroundStyle(.secondary)
                }
                if !anatomy.architectures.isEmpty {
                    Divider()
                    Text("Architectures").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(anatomy.architectures.prefix(12)) { entry in
                        HStack(spacing: 10) {
                            Text(entry.component).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(entry.summary).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if anatomy.architectures.count > 12 {
                        Text("and \(anatomy.architectures.count - 12) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .font(.callout).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Technology

    private func technology(_ anatomy: BundleAnatomy) -> some View {
        GroupBox("Technology") {
            VStack(alignment: .leading, spacing: 14) {
                Text("What the bundle appears to be built on, concluded from the files it ships. This is information about how the application was made, not a verdict on it.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(anatomy.runtimes) { runtime in
                    VStack(alignment: .leading, spacing: 6) {
                        Label(runtime.kind.rawValue, systemImage: runtime.kind.symbol)
                            .fontWeight(.medium)
                        Text(runtime.kind.explanation).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(runtime.evidence.prefix(6).enumerated()), id: \.offset) { _, piece in
                            Text("• \(piece)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if runtime.evidence.count > 6 {
                            Text("and \(runtime.evidence.count - 6) more")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Duplicates

    private func duplicates(_ anatomy: BundleAnatomy) -> some View {
        let redundant = anatomy.duplicates.reduce(0) { $0 + $1.redundantBytes }
        return DisclosureGroup("Shipped More Than Once · \(FileSize.string(redundant)) redundant") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Components are matched by name; resources by name and size. Equal size is strong evidence of the same file, not proof — use Compare Bytes for certainty. Copies at different versions cannot simply be shared, so this is a measurement rather than a suggestion.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(anatomy.duplicates) { duplicate in
                    DuplicateRow(duplicate: duplicate, bundleURL: anatomy.url, downloaded: downloaded)
                }
            }
            .font(.callout).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Scripts

    private func scripts(_ anatomy: BundleAnatomy) -> some View {
        DisclosureGroup("Scripts (\(anatomy.scripts.count))") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Scripts the bundle ships. The interpreter comes from the file's own first line, read as bytes — nothing here was run, sourced or evaluated.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(anatomy.scripts.prefix(60)) { script in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: script.isExecutable ? "bolt.fill" : "doc.plaintext")
                            .foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(script.path).font(.callout.monospaced()).lineLimit(1)
                                .truncationMode(.middle)
                            Text(script.interpreter.map { "\(script.language.rawValue) · \($0)" }
                                 ?? "\(script.language.rawValue) · no shebang")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(script.isExecutable ? "Executable" : "Not executable")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if anatomy.scripts.count > 60 {
                    Text("and \(anatomy.scripts.count - 60) more").font(.caption).foregroundStyle(.secondary)
                }
            }
            .font(.callout).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Observations

    @ViewBuilder
    private func observations(_ anatomy: BundleAnatomy) -> some View {
        if !anatomy.observations.isEmpty {
            GroupBox {
                VStack(alignment: .leading, spacing: 14) {
                    Text("An observation is something worth knowing about this bundle. It is not a problem, a warning or a security verdict.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(anatomy.observations) { observation in
                        VStack(alignment: .leading, spacing: 6) {
                            Label {
                                Text(observation.title).fontWeight(.medium)
                            } icon: {
                                Image(systemName: observation.symbol)
                                    .foregroundStyle(observation.weight == .notable ? Color.orange : Color.secondary)
                            }
                            Text(observation.detail).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(Array(observation.evidence.enumerated()), id: \.offset) { _, piece in
                                Text("• \(piece)").font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Observations (\(anatomy.observations.count))")
            }
        }
    }

    // MARK: Declarations

    private func declarations(_ anatomy: BundleAnatomy) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            BundleMetadataView(metadata: anatomy.metadata, issue: anatomy.metadataIssue,
                               modificationDate: report.modificationDate)
            if let metadata = anatomy.metadata {
                if !metadata.exportedTypes.isEmpty || !metadata.importedTypes.isEmpty {
                    typeDeclarations(metadata)
                }
                if !metadata.launchEnvironment.isEmpty {
                    DisclosureGroup("Launch Environment (\(metadata.launchEnvironment.count))") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("LSEnvironment asks Launch Services to set these variables when the process starts. They are shown exactly as written; nothing is expanded or evaluated.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            ForEach(metadata.launchEnvironment) { variable in
                                LabeledContent(variable.name) {
                                    Text(variable.value).font(.callout.monospaced()).textSelection(.enabled)
                                }
                            }
                        }
                        .font(.callout).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack(spacing: 10) {
                Button("Raw Info.plist…", systemImage: "doc.text.magnifyingglass") { isShowingPropertyList = true }
                    .disabled(downloaded && downloadedPropertyList == nil)
                if !downloaded {
                Button("Compare Bundles…", systemImage: "arrow.left.arrow.right") { isShowingComparison = true }
                Menu {
                    Button("Bundle Report as Markdown…", systemImage: "doc.richtext") { isExportingMarkdown = true }
                    Button("Bundle Report as JSON…", systemImage: "curlybraces") { isExportingJSON = true }
                    Divider()
                    Button("Copy Markdown Report", systemImage: "doc.on.doc") {
                        copy(BundleExport.markdown(anatomy))
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .menuStyle(.button).fixedSize()
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
    }

    private func typeDeclarations(_ metadata: BundleMetadata) -> some View {
        DisclosureGroup("Type Identifiers (\(metadata.exportedTypes.count + metadata.importedTypes.count))") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Exported types are ones this bundle defines and owns. Imported types are defined elsewhere and merely recognized here.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                declaredTypeList("Exported", metadata.exportedTypes)
                declaredTypeList("Imported", metadata.importedTypes)
            }
            .font(.callout).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func declaredTypeList(_ title: String, _ types: [BundleMetadata.DeclaredType]) -> some View {
        if !types.isEmpty {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(types.enumerated()), id: \.offset) { _, type in
                VStack(alignment: .leading, spacing: 3) {
                    Text(type.identifier).font(.callout.monospaced()).textSelection(.enabled)
                    if let describedAs = type.describedAs { Text(describedAs).foregroundStyle(.secondary) }
                    if !type.extensions.isEmpty {
                        Text("Extensions: " + type.extensions.map { ".\($0)" }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !type.conformsTo.isEmpty {
                        Text("Conforms to: " + type.conformsTo.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !type.mimeTypes.isEmpty {
                        Text("MIME: " + type.mimeTypes.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// One duplicated item, with the option to settle the question by reading the bytes.
///
/// The check is per finding and on demand. Hashing a whole bundle to answer a question nobody
/// asked is how an inspector becomes unusable, but a reader looking at one specific finding is
/// entitled to certainty rather than "same name, same size".
private struct DuplicateRow: View {
    let duplicate: BundleDuplicate
    let bundleURL: URL
    var downloaded = false

    @State private var identical: Bool?
    @State private var isComparing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: duplicate.kind == .resource ? "doc.on.doc" : "square.on.square")
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text(duplicate.name).fontWeight(.medium)
                Spacer(minLength: 8)
                Text("\(duplicate.copies) copies")
                    .font(.caption).foregroundStyle(.secondary)
                Text(FileSize.string(duplicate.redundantBytes))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 80, alignment: .trailing)
            }
            Text("\(duplicate.kind.rawValue) · \(duplicate.versionSummary) · "
                 + "\(FileSize.string(duplicate.totalBytes)) in total")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(duplicate.paths.prefix(6).enumerated()), id: \.offset) { index, path in
                Text("• \(path)  —  \(FileSize.string(duplicate.sizes[index]))")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if duplicate.paths.count > 6 {
                Text("and \(duplicate.paths.count - 6) more").font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                if !downloaded { Button("Compare Bytes", systemImage: "equal.square") { compare() }
                    .disabled(isComparing || identical != nil) }
                if isComparing { ProgressView().controlSize(.small) }
                if let identical {
                    Label(identical ? "Every copy holds the same bytes" : "The copies differ",
                          systemImage: identical ? "checkmark.circle" : "xmark.circle")
                        .font(.caption)
                }
            }
            .buttonStyle(.bordered).controlSize(.small).padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func compare() {
        guard !downloaded else { return }
        isComparing = true
        let urls = duplicate.paths.map { bundleURL.appendingPathComponent($0) }
        Task.detached(priority: .userInitiated) {
            // Every copy against the first: if each matches it, they all match each other.
            var same = true
            for other in urls.dropFirst() {
                guard let result = BundleDuplicateDetector.areIdentical(urls[0], other) else { same = false; break }
                if !result { same = false; break }
            }
            let outcome = same
            await MainActor.run {
                identical = outcome
                isComparing = false
            }
        }
    }
}
