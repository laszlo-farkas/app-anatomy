import SwiftUI

/// Re-runs the uninstall analysis once the facts it depends on have been read.
///
/// The scan needs the signature for declared application groups and the bundle report for
/// the application's own size, so it waits for both. Waiting is what keeps it to one scan
/// per selection instead of one per fact that arrives.
private struct UninstallScanKey: Equatable {
    let application: URL?
    let securityReady: Bool
    let bundleReady: Bool
}

struct ContentView: View {
    @Environment(ApplicationStore.self) private var store
    @State private var inspectorPresented = false
    @State private var inspectorNode: AnatomyNode?
    @State private var isDropTargeted = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Owned here so the inspector summary and the Uninstall section share one scan.
    @State private var uninstallSession = UninstallSession()
    @State private var session = InspectionSession()
    /// The Overview first: it is the surface that answers what the application is before
    /// anybody has chosen a question to ask about it.
    @State private var section: InspectionSection = .summary
    @State private var shortcutInbox = AnatomyShortcutInbox.shared
    /// The Uninstall action, opened from the toolbar, the hero menu, or the related-file rows in
    /// the trailing inspector.
    @State private var isUninstalling = false

    init(inspectorInitiallyPresented: Bool = false, initialInspectorNode: AnatomyNode? = nil) {
        _inspectorPresented = State(initialValue: inspectorInitiallyPresented)
        _inspectorNode = State(initialValue: initialInspectorNode)
    }

    /// The native inspector column. Its visibility toggle lives in the toolbar.
    ///
    /// A selected bundle component takes precedence; otherwise the inspector shows what the
    /// selected application stores on disk. The application's own summary is the Overview's.
    @ViewBuilder
    private var inspectorColumn: some View {
        if let inspectorNode {
            VStack(spacing: 0) {
                HStack {
                    Text("Component").font(.headline)
                    Spacer()
                    Button("Back to App Summary", systemImage: "chevron.backward") { self.inspectorNode = nil }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                NodeInspectorView(node: inspectorNode,
                                  components: session.report?.root.components ?? [],
                                  fileFingerprintSubject: session.report.flatMap { report in
                                      ExactFileFingerprint.Subject.installed(selected: store.selectedApplication?.url,
                                          reportRoot: report.root.url, node: inspectorNode, inspectionDate: report.inspectedAt)
                                  },
                                  showApplicationSecurity: { section = .security })
                    .id(inspectorNode.url)
            }
        } else if store.selectedApplication != nil {
            AppSummaryInspector(
                report: session.report,
                related: uninstallSession.report,
                isScanningRelated: uninstallSession.isScanning,
                showUninstall: { isUninstalling = true }
            )
        } else {
            ContentUnavailableView("No Application Selected", systemImage: "sidebar.right",
                                   description: Text("Select an application to see what it stores on disk and what it has left outside its bundle."))
        }
    }

    var body: some View {
        @Bindable var store = store

        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } content: {
            Group { if store.scope == .downloads { DownloadsListView() } else { ApplicationListView() } }
                .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 340)
        } detail: {
            if store.scope == .downloads {
                if let url = store.packageToInspect {
                    GeometryReader { available in
                        PackageInspectionView(url: url, embedded: true).id(url)
                            .frame(width: available.size.width, height: available.size.height)
                            .clipped()
                    }
                } else {
                    ContentUnavailableView("Select a Download", systemImage: "shippingbox",
                        description: Text("Inspect a ZIP, DMG or PKG before installation. No contained app is run."))
                }
            } else {
            DetailView(application: store.selectedApplication, session: session, section: $section,
                       inspectorPresented: $inspectorPresented, inspectorNode: $inspectorNode,
                       uninstallSession: uninstallSession, isUninstalling: $isUninstalling)
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .inspector(isPresented: $inspectorPresented) {
                    inspectorColumn
                        .inspectorColumnWidth(min: 280, ideal: 330, max: 460)
                }
            }
        }
        // The section deliberately survives a change of application, so the same pane can be
        // compared across apps. Only the component selection, which belongs to one bundle,
        // is cleared.
        .onChange(of: store.scope) { _, chosen in
            if chosen == .downloads {
                inspectorNode = nil
                inspectorPresented = false
                store.selection = nil
            }
        }
        .onChange(of: store.selection) { _, _ in
            inspectorNode = nil
            // A comparison asked for about one application is not a comparison of the next one.
            store.pendingComparison = nil
        }
        // …and a request the reader navigated away from is one they changed their mind about,
        // rather than one that should fire whenever they next open that pane.
        .onChange(of: section) { _, chosen in
            if let pending = store.pendingComparison, pending.section != chosen {
                store.pendingComparison = nil
            }
        }
        // A sidebar destination may ask for a particular section. It is a one-shot request,
        // cleared once honoured, so it cannot keep overriding the user's own choice.
        .onChange(of: store.preferredSection) { _, requested in
            guard let requested else { return }
            section = requested
            store.preferredSection = nil
        }
        // The scan reads declared application groups out of the signature, so it waits for
        // the security check; otherwise a group container is missed on the first pass.
        .task(id: UninstallScanKey(application: store.selection, securityReady: !session.isCheckingSecurity,
                                   bundleReady: session.report != nil)) {
            guard let application = store.selectedApplication, !session.isCheckingSecurity,
                  session.report != nil else { return }
            await uninstallSession.scan(.inspecting(application, report: session.report,
                                                    signature: session.signature, store: store))
        }
        .onChange(of: store.filteredApplications.map(\.id)) { _, ids in
            if let selected = store.selection, !ids.contains(selected) { store.selection = nil }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            if PackageInspection.Kind(url: url) != nil {
                store.inspectDownload(url)
            } else { Task { await store.importApplications([url]) } }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL), !store.isImporting else { return false }
            if urls.contains(where: { PackageInspection.Kind(url: $0) != nil }) {
                guard urls.count == 1 else {
                    store.importError = "Inspect one download at a time."
                    return false
                }
                store.inspectDownload(urls[0])
            } else { Task { await store.importApplications(urls) } }
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .alert("Could Not Import Applications", isPresented: Binding(
            get: { store.importError != nil }, set: { if !$0 { store.importError = nil } }
        )) { Button("OK", role: .cancel) { store.importError = nil } } message: {
            Text(store.importError ?? "")
        }
        .preferredColorScheme(store.appearance == "System" ? nil : (store.appearance == "Dark" ? .dark : .light))
        .task {
            store.observeRunningApplications()
            await store.loadLibraryIfNeeded()
        }
        .task(id: shortcutInbox.pending?.id) {
            guard let id = shortcutInbox.pending?.id,
                  let request = shortcutInbox.take(id: id,
                      acceptedRevision: UserDefaults.standard.integer(forKey: TermsAcceptance.key)) else { return }
            if request.destination == .download {
                store.choosePackage()
                return
            }
            // Use existing application discovery and native navigation. No arbitrary
            // paths, upload, new monitoring enrollment or installed app execution.
            store.preferredSection = nil
            store.pendingComparison = nil
            store.anatomyFocus = nil
            section = request.section
            if let name = request.applicationName {
                store.scope = .all
                store.selection = nil
                store.searchText = name
                if let match = request.uniqueApplication(in: store.applications),
                   store.filteredApplications.contains(where: { $0.id == match.id }) {
                    store.selection = match.id
                }
            } else if store.selectedApplication == nil {
                store.scope = .all
                store.searchText = ""
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Toggle Inspector", systemImage: "sidebar.right") { inspectorPresented.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .disabled(store.scope == .downloads)
            }
            ToolbarItem {
                Button("Inspect Application…", systemImage: "plus") { store.chooseApplications() }
                    .disabled(store.isImporting)
            }
            ToolbarItem {
                Button("Inspect Download…", systemImage: "shippingbox") { store.choosePackage() }
                    .disabled(store.isImporting)
            }
            ToolbarItem {
                Button {
                    Task { await store.reload() }
                } label: {
                    Label("Rescan Applications", systemImage: "arrow.triangle.2.circlepath")
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(store.isLoading)
            }
        }
    }
}
