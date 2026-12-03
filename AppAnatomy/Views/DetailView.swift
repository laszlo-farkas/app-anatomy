import AppKit
import SwiftUI

struct DetailView: View {
    let application: InstalledApplication?
    @Environment(ApplicationStore.self) private var store
    /// Owned by ContentView so the trailing inspector can summarise the same results.
    let session: InspectionSession
    let uninstallSession: UninstallSession
    @Binding var section: InspectionSection
    @State private var selectedNodeID: String?
    /// Owned here: the privacy read is per application and is not shared with the inspector.
    @State private var privacySession = PrivacySession()
    /// Owned here for the same reason: one entitlement read per selected application.
    @State private var entitlementsSession = EntitlementsSession()
    /// The bundle analysis, derived from the report the inspection session already holds.
    @State private var bundleSession = BundleSession()
    /// The unified application model. Owned here because it is per application and, unlike the
    /// panes above, it assembles from the results of all of them.
    @State private var anatomySession = ApplicationAnatomySession()
    @Binding var inspectorPresented: Bool
    @Binding var inspectorNode: AnatomyNode?
    @State private var revision = 0
    /// The reader's own choice to give the pane the list's width back.
    @State private var sectionsHidden = false
    /// Owned by ContentView, because the trailing inspector's related-file rows open the same
    /// action from outside this view.
    @Binding var isUninstalling: Bool
    @State private var isChoosingComparison = false

    /// How wide the navigation and the pane together have to be before the list is affordable.
    ///
    /// Not a round number: the list takes `listWidth`, and at the application's minimum window
    /// size the pane gets about 696pt today — which the Network pane already struggles with. The
    /// list may only appear when the pane keeps at least that, so the navigation never makes a
    /// pre-existing narrow-layout problem worse.
    private static let listWidth: CGFloat = 196
    private static let listThreshold: CGFloat = 900

    init(application: InstalledApplication?, session: InspectionSession, section: Binding<InspectionSection>,
         inspectorPresented: Binding<Bool>, inspectorNode: Binding<AnatomyNode?>,
         uninstallSession: UninstallSession, isUninstalling: Binding<Bool>) {
        self.application = application
        self.session = session
        self.uninstallSession = uninstallSession
        _section = section
        _inspectorPresented = inspectorPresented
        _inspectorNode = inspectorNode
        _isUninstalling = isUninstalling
    }

    private var selectedNode: AnatomyNode? {
        guard let id = selectedNodeID, let root = session.report?.root else { return nil }
        func find(_ node: AnatomyNode) -> AnatomyNode? {
            if node.id == id { return node }
            for child in node.children ?? [] { if let result = find(child) { return result } }
            return nil
        }
        return find(root)
    }

    var body: some View {
        Group {
            if let application {
                VStack(spacing: 0) {
                    hero(application)
                    // The navigation and the pane share this space, and how they share it depends
                    // on how much there is. Measured with a GeometryReader on the row that holds
                    // both: the subtler observers reported a width once and never again.
                    GeometryReader { proxy in
                        let showsList = proxy.size.width >= Self.listThreshold && !sectionsHidden
                        VStack(spacing: 0) {
                            if !showsList { compactNavigation }
                            Divider()
                            HStack(spacing: 0) {
                                if showsList {
                                    sectionList(application)
                                        .frame(width: Self.listWidth)
                                    Divider()
                                }
                                sectionContent(application)
                                    .labeledContentStyle(InspectionFieldStyle())
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .toolbar {
                            ToolbarItemGroup {
                                if proxy.size.width >= Self.listThreshold {
                                    Button("Sections", systemImage: "sidebar.leading") {
                                        sectionsHidden.toggle()
                                    }
                                    .help(sectionsHidden ? "Show the section list" : "Hide the section list")
                                }
                                Button("Compare Application…", systemImage: "arrow.left.arrow.right") {
                                    isChoosingComparison = true
                                }
                                .help("Compare this application's bundle or signature with another build")
                                Button("Uninstall…", systemImage: "trash") { isUninstalling = true }
                                    .help("See what removing this application would leave behind")
                                Button("Inspect Again", systemImage: "arrow.clockwise") { revision += 1 }
                                    .keyboardShortcut("r")
                                Button(store.watchlist.contains(application.id) ? "Remove from Watchlist" : "Add to Watchlist", systemImage: store.watchlist.contains(application.id) ? "star.fill" : "star") {
                                    store.toggleWatchlist(application.id)
                                }
                            }
                        }
                    }
                    statusBar
                }
                .navigationTitle(application.name)
                .focusedSceneValue(\.sectionNavigator, SectionNavigator(
                    current: section, select: { section = $0 }))
                .sheet(isPresented: $isUninstalling) { uninstallSheet(application) }
                .confirmationDialog("Compare \(application.name) with another build",
                                    isPresented: $isChoosingComparison, titleVisibility: .visible) {
                    // Two application-level comparisons, each run by the pane that already owns
                    // it. Comparing one binary with another stays in Components, where the binary
                    // is, and comparing bytes stays on the file: this action does not pretend to
                    // subsume either.
                    Button("Compare Bundles…") { ask(.bundles) }
                    Button("Compare Signatures…") { ask(.signatures) }
                    Button("Cancel", role: .cancel) {}
                }
                .task(id: "\(application.id.path):\(revision):\(store.scanRevision)") {
                    selectedNodeID = nil
                    inspectorNode = nil
                    bundleSession.reset()
                    anatomySession.reset()
                    await session.inspect(application.url, refresh: revision > 0)
                    if !Task.isCancelled, session.report != nil { store.recordInspection(application.url) }
                }
                .onChange(of: selectedNodeID) { _, value in
                    inspectorNode = selectedNode
                    if value != nil { inspectorPresented = true }
                }
            } else {
                ContentUnavailableView {
                    Label("Select an Application", systemImage: "macwindow")
                } description: {
                    Text("Explore an installed app, or drag an application here from Finder.")
                } actions: {
                    Button("Inspect Application…") { store.chooseApplications() }.buttonStyle(.glassProminent)
                }
            }
        }
    }

    // MARK: Navigation

    /// Sends the reader to the pane that owns a comparison, and asks it to start.
    private func ask(_ comparison: ComparisonRequest) {
        section = comparison.section
        store.pendingComparison = comparison
    }

    /// Whether the application has processes right now, as the library already watches it. The
    /// group header needs a state, not a sample: taking one here would inspect an application
    /// because somebody looked at a list.
    private func isRunning(_ app: InstalledApplication) -> Bool {
        store.runningApplicationPaths.contains(app.canonicalPath)
    }

    private var isRunningSelection: Bool {
        application.map(isRunning) ?? false
    }

    /// The grouped list, shown when the pane can afford it.
    private func sectionList(_ app: InstalledApplication) -> some View {
        List(selection: $section) {
            Section {
                ForEach(InspectionSection.wholeApplication, id: \.self) {
                    row($0, isRunning: isRunning(app))
                }
            }
            ForEach(SectionGroup.allCases, id: \.self) { group in
                Section {
                    ForEach(group.sections, id: \.self) { row($0, isRunning: isRunning(app)) }
                } header: {
                    HStack(spacing: 4) {
                        Text(group.rawValue)
                        if let state = group.state(isRunning: isRunning(app)) {
                            Text("· \(state)")
                                .foregroundStyle(isRunning(app) ? .tertiary : .secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel([group.rawValue, group.state(isRunning: isRunning(app))]
                        .compactMap { $0 }.joined(separator: ", "))
                }
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("Sections of \(app.name)")
    }

    private func row(_ item: InspectionSection, isRunning: Bool) -> some View {
        let unavailable = item.needsRunningApplication && !isRunning
        return VStack(alignment: .leading, spacing: 1) {
            Label(item.rawValue, systemImage: item.symbol)
            Text(item.promise).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.vertical, 1)
        // Never disabled. A reader has to be able to open it and be told why it is empty.
        .foregroundStyle(unavailable ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(unavailable
            ? "\(item.rawValue). \(item.promise). Nothing is running, so there is nothing to observe."
            : "\(item.rawValue). \(item.promise)")
        .tag(item)
    }

    /// The same hierarchy as one control, for when the pane cannot spare the width. Same groups,
    /// same order, same names: navigation is never simply absent.
    private var compactNavigation: some View {
        HStack {
            Menu {
                ForEach(InspectionSection.wholeApplication, id: \.self) { item in
                    Button(item.rawValue) { section = item }
                }
                ForEach(SectionGroup.allCases, id: \.self) { group in
                    Section([group.rawValue, group.state(isRunning: isRunningSelection)]
                        .compactMap { $0 }.joined(separator: " · ")) {
                        ForEach(group.sections, id: \.self) { item in
                            Button(item.rawValue) { section = item }
                        }
                    }
                }
            } label: {
                Label(section.rawValue, systemImage: section.symbol)
            }
            .menuStyle(.button).fixedSize()
            .accessibilityLabel("Section, \(section.rawValue)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.bottom, 14).padding(.top, 2)
    }

    /// Uninstall is an action, so it arrives as one: the same analysis and the same removal flow,
    /// in a sheet rather than as a peer of the panes that only read.
    private func uninstallSheet(_ app: InstalledApplication) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Uninstall \(app.name)").font(.headline)
                Spacer()
                Button("Done") { isUninstalling = false }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            UninstallView(application: app, report: session.report, signature: session.signature,
                          session: uninstallSession)
                .labeledContentStyle(InspectionFieldStyle())
        }
        .frame(width: 1000, height: 740)
        .environment(store)
    }

    private func hero(_ app: InstalledApplication) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                AppIconView(applicationURL: app.url, size: 72).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.url.lastPathComponent).font(.largeTitle.bold()).lineLimit(1)
                    Text(app.displayVersion).font(.callout).foregroundStyle(.secondary)
                    Text(app.bundleIdentifier ?? "No bundle identifier")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    Text(app.url.path)
                        .font(.caption.monospaced()).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    if let report = session.report {
                        Text(FileSize.string(report.root.bytes))
                            .font(.title3.bold())
                        Text(report.issues.isEmpty ? "Application Size" : "Application Size · Partial")
                            .font(.caption).foregroundStyle(.secondary)
                        if let modified = report.modificationDate {
                            Text(modified.formatted(date: .abbreviated, time: .omitted))
                                .font(.callout).padding(.top, 8)
                            Text("Last Modified").font(.caption).foregroundStyle(.secondary)
                        }
                    } else if session.isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            badges
            quickActions(app)
        }
        .padding(20)
    }

    /// Only facts the inspection actually established appear here.
    @ViewBuilder
    private var badges: some View {
        let architectures = session.report.map(mainArchitectures) ?? []
        if !architectures.isEmpty || session.signature != nil {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(Self.architectureBadges(architectures), id: \.self) { name in
                    HeroBadge(title: name, symbol: "cpu", state: nil)
                }
                if let signature = session.signature {
                    HeroBadge(title: signature.distribution.rawValue, symbol: "seal",
                              state: signature.notarization, help: signature.distribution.explanation)
                    if signature.hardenedRuntime != .unknown {
                        HeroBadge(title: "Hardened Runtime", symbol: "lock.shield",
                                  state: signature.hardenedRuntime)
                    }
                    if signature.sandbox != .unknown {
                        HeroBadge(title: "Sandboxed", symbol: "shield.lefthalf.filled",
                                  state: signature.sandbox)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "Universal" is a property of the slices present, not an extra architecture.
    private static func architectureBadges(_ architectures: [String]) -> [String] {
        guard !architectures.isEmpty else { return [] }
        let names = architectures.map { name -> String in
            if name.hasPrefix("arm64") { return "Apple Silicon" }
            if name == "x86_64" || name == "i386" { return "Intel" }
            return name
        }
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        return unique.count > 1 ? unique + ["Universal"] : unique
    }

    private func quickActions(_ app: InstalledApplication) -> some View {
        HStack(spacing: 10) {
            Button("Open", systemImage: "arrow.up.forward.app") {
                NSWorkspace.shared.openApplication(at: app.url, configuration: .init())
            }
            .buttonStyle(.glassProminent)
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            }
            .buttonStyle(.glass)
            Menu {
                Button("Show Package Contents", systemImage: "shippingbox") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: app.url.path)
                }
                Button("View Code Signature", systemImage: "signature") { section = .security }
                Button("Scan for Leftovers", systemImage: "trash.slash") { isUninstalling = true }
                Divider()
                Button("Copy Bundle Identifier", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(app.bundleIdentifier ?? "", forType: .string)
                }
                .disabled(app.bundleIdentifier == nil)
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(app.url.path, forType: .string)
                }
            } label: {
                Label("More Actions", systemImage: "ellipsis")
            }
            .menuStyle(.button).buttonStyle(.glass).fixedSize()
            .labelStyle(.iconOnly)
            .help("More actions")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func sectionContent(_ app: InstalledApplication) -> some View {
        if section == .security {
            // The deep analysis runs on its own schedule: the summary above comes from the
            // inspection session, and this pane verifies, enumerates and explains separately.
            CodeSignatureView(url: app.url, name: app.url.lastPathComponent,
                              showEntitlements: { section = .entitlements })
                .id(app.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if section == .entitlements {
            // Reads every signed component itself rather than the one signature the inspection
            // session holds: an application's entitlements are not one answer.
            EntitlementsView(application: app, signature: session.signature,
                             session: entitlementsSession,
                             showCodeSignature: { section = .security })
                .id(app.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if section == .privacy {
            // Reads the bundle itself rather than the tree, so it does not wait on the inspection.
            PrivacyView(application: app, signature: session.signature, session: privacySession,
                        show: { section = $0 })
                .id(app.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if section == .summary {
            // Composed from what the other inspectors established; it runs no static analysis of
            // its own and takes one runtime reading. Deliberately not behind the file scan: who
            // signed an application and what it is able to reach do not depend on counting its
            // files, and making those answers wait for a 1.5 GB bundle to be walked is making
            // them wait for nothing.
            OverviewView(application: app, report: session.report, isScanning: session.isLoading,
                         inspectedSignature: session.signature,
                         bundleSession: bundleSession, privacySession: privacySession,
                         entitlementsSession: entitlementsSession,
                         show: { section = $0 })
                .id(app.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report = session.report {
            switch section {
            case .summary:
                EmptyView()   // handled above, before the scan is waited on
            case .overview:
                BundleView(application: app, report: report, signature: session.signature,
                           session: bundleSession, show: { section = $0 })
            case .contents:
                AnatomyView(report: report, componentsOnly: false, selectedNodeID: $selectedNodeID)
            case .components:
                // The component explorer needs the analysis; while it is being worked out the
                // file-derived component list is already correct and is shown in its place.
                if let anatomy = bundleSession.anatomy {
                    BundleExplorerView(anatomy: anatomy, selectedNodeID: $selectedNodeID,
                                       show: { section = $0 }, session: bundleSession, report: report)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    AnatomyView(report: report, componentsOnly: true, selectedNodeID: $selectedNodeID)
                        .task(id: report.inspectedAt) {
                            await bundleSession.analyze(report: report, signature: session.signature)
                        }
                }
            case .anatomy:
                ApplicationAnatomyView(application: app, session: anatomySession, report: report,
                                       signature: session.signature,
                                       uninstall: uninstallSession.report,
                                       selectedNodeID: $selectedNodeID)
                    // A different application is a different graph: its focus, filters and
                    // collapsed clusters should not be inherited from the one looked at before.
                    .id(app.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .network:
                NetworkView(application: app, executableName: report.metadata?.executable,
                            signature: session.signature, show: { section = $0 })
                    // A different application is a different session: its hosts, filters and
                    // selection should not be inherited from the one looked at before.
                    .id(app.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .live:
                LiveAnatomyView(application: app, executableName: report.metadata?.executable,
                                teamIdentifier: session.signature?.teamID,
                                selectedNodeID: $selectedNodeID, show: { section = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .openFiles:
                OpenFilesView(application: app, executableName: report.metadata?.executable,
                              show: { section = $0 })
                    // A different application is a different session: its search, its open
                    // groups and its selected object should not be inherited from the last one.
                    .id(app.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .uninstall:
                UninstallView(application: app, report: report, signature: session.signature,
                              session: uninstallSession)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            default: EmptyView()
            }
        } else if let failure = session.failure {
            ContentUnavailableView("Inspection Failed", systemImage: "exclamationmark.triangle", description: Text(failure))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView("Inspecting bundle…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func mainArchitectures(_ report: AnatomyReport) -> [String] {
        guard let executable = report.metadata?.executable else { return [] }
        return report.root.components.first { $0.id == "Contents/MacOS/\(executable)" }?.architectures ?? []
    }

    private var statusBar: some View {
        HStack {
            if let report = session.report {
                Text("\(session.isCached ? "Cached snapshot" : "Inspected") · \(report.inspectedAt.formatted(date: .omitted, time: .shortened))")
                if !report.issues.isEmpty { Label("Partial results", systemImage: "exclamationmark.triangle") }
            }
            Spacer()
            Text("Read-only")
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 8)
        .background(.bar)
    }

}

// MARK: - Reaching the sections from the menu bar

/// What the Go menu needs in order to move around one application's sections.
///
/// A small value rather than a navigation framework: it carries where the reader is and how to
/// send them somewhere else, and the window that owns the selection publishes it.
struct SectionNavigator: Equatable {
    let current: InspectionSection
    let select: (InspectionSection) -> Void

    static func == (lhs: SectionNavigator, rhs: SectionNavigator) -> Bool {
        lhs.current == rhs.current
    }

    func stepped(by delta: Int) -> InspectionSection? { current.stepped(by: delta) }
}

struct SectionNavigatorKey: FocusedValueKey {
    typealias Value = SectionNavigator
}

extension FocusedValues {
    var sectionNavigator: SectionNavigator? {
        get { self[SectionNavigatorKey.self] }
        set { self[SectionNavigatorKey.self] = newValue }
    }
}
