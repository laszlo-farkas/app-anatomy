import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Anatomy pane: one application, everything it is made of, and how those parts connect.
///
/// The question is not "what components does this app contain?" — the Components pane answers
/// that — but "how do they fit together, and why does App Anatomy believe they do?". So the
/// selection here is not only of things but of *connections*: choosing an edge opens the reasons
/// behind it, the analyzer that found each of them, and how much each one can carry alone.
///
/// Three modes over one model. Tree is the default because it works with a keyboard and with
/// VoiceOver, and the rule is that the picture must never be the only way to reach a fact. Graph
/// is the same model drawn. Structure is the older bundle diagram, kept because it answers a
/// narrower question — what shape is this bundle — that the relationship graph deliberately does
/// not privilege.
struct ApplicationAnatomyView: View {
    let application: InstalledApplication
    let session: ApplicationAnatomySession
    /// The file scan and signature the inspection session already holds, so the anatomy does
    /// not walk the bundle a second time.
    let report: AnatomyReport?
    let signature: CodeSignature?
    /// The related-file scan, where one has been run. Never started from here.
    let uninstall: UninstallReport?
    /// Reveals a component in the Contents and Components lists, which is the selection the
    /// rest of the app shares.
    @Binding var selectedNodeID: String?

    /// The view modes, which belong to the focus request so another pane can ask for one.
    typealias Mode = AnatomyFocusRequest.Mode

    @AppStorage("anatomyViewMode") private var mode = Mode.tree
    @State private var filter = AnatomyFilter.default
    @State private var selectedEntity: AnatomyEntity.ID?
    @State private var selectedRelationship: AnatomyRelationship.ID?
    /// Top-level rows start open; this records only the ones deliberately closed.
    @State private var collapsedTopLevel: Set<String> = []
    @State private var showsObservations = false
    @State private var exportFailure: String?
    @Environment(ApplicationStore.self) private var store

    /// Whether anything of this application is running, which is what decides whether the
    /// runtime band is worth sampling. Read from the store's own watch of running applications
    /// rather than by looking at the process table again.
    private var isRunning: Bool { store.runningApplicationPaths.contains(application.canonicalPath) }

    /// The graph as the filters leave it. Recomputed when either changes, which is cheap next
    /// to assembling it and much cheaper than filtering inside every row.
    private var visible: ApplicationAnatomy? {
        session.anatomy?.filtered(by: filter)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let anatomy = session.anatomy {
                content(anatomy)
            } else if session.isAssembling {
                ProgressView(session.stage ?? "Assembling the anatomy…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure = session.failure {
                ContentUnavailableView("Anatomy Could Not Be Assembled", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Waiting for the bundle inspection…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let anatomy = session.anatomy { status(anatomy) }
        }
        .task(id: AssemblyKey(application: application.url, hasReport: report != nil,
                              hasSignature: signature != nil, hasUninstall: uninstall != nil)) {
            // Waits for the file scan, which is the only input it cannot produce itself and the
            // one that makes every other stage cheaper.
            guard report != nil else { return }
            await session.assemble(application: application.url, report: report, signature: signature,
                                   uninstall: uninstall, includeRuntime: isRunning)
        }
        // A request from another pane: focus this component, and show it.
        //
        // Held rather than consumed until it can be honoured. A reader pressing "Show Members"
        // in the entitlements pane usually arrives here before the graph has been assembled at
        // all, and a request answered against an empty graph is a request thrown away.
        .onChange(of: store.anatomyFocus) { _, _ in honourPendingFocus() }
        .onChange(of: session.anatomy?.createdAt) { _, _ in honourPendingFocus() }
        .onChange(of: session.isAssembling) { _, _ in honourPendingFocus() }
        .onAppear { honourPendingFocus() }
        .alert("Could Not Export", isPresented: Binding(
            get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } }
        )) { Button("OK", role: .cancel) { exportFailure = nil } } message: {
            Text(exportFailure ?? "")
        }
    }

    /// One assembly per application and per set of inputs that have arrived.
    private struct AssemblyKey: Equatable {
        let application: URL
        let hasReport: Bool
        let hasSignature: Bool
        let hasUninstall: Bool
    }

    // MARK: Chrome

    /// Everything in the chrome is kept to one line and allowed to truncate.
    ///
    /// The detail column can be dragged narrow, and a `Text` with no line limit inside a
    /// squeezed `HStack` wraps mid-word into a column of syllables. Truncating a title is a
    /// small loss; a heading broken into "Ana-to-my" is unreadable. The counts drop out
    /// entirely rather than fight the controls for room.
    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Relationships").font(.headline).lineLimit(1).fixedSize()
                    // Which graph this is. The same engine builds a static graph and, when the
                    // application is running, one that also holds its processes — and until now
                    // nothing said which one a reader was looking at.
                    Text(isRunning
                         ? "Structure, signing, capabilities and what is running now"
                         : "Structure, signing and capabilities")
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                if let anatomy = session.anatomy {
                    ViewThatFits(in: .horizontal) {
                        counts(summary(anatomy))
                        counts(briefSummary(anatomy))
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                Spacer(minLength: 8)
                TextField("Search the anatomy", text: $filter.search)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 90, maxWidth: 220)
                    .help("Searches names, paths, identifiers and every attribute an inspector recorded")
                Picker("View", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                exportMenu
            }
            HStack(spacing: 8) {
                if let focus = filter.focus, let entity = session.anatomy?.entity(focus) {
                    breadcrumb(entity)
                }
                Spacer(minLength: 0)
                filters
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }

    /// Where the reader is, and the way back out.
    private func breadcrumb(_ entity: AnatomyEntity) -> some View {
        HStack(spacing: 6) {
            Button(session.anatomy?.application.name ?? application.name) {
                filter.focus = nil
            }
            .buttonStyle(.link)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
            Text(entity.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            Stepper(value: $filter.depth, in: 1...5) {
                Text("Depth \(filter.depth)").font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize()
            Button("Clear Focus", systemImage: "xmark.circle") { filter.focus = nil }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .font(.callout)
    }

    private var filters: some View {
        HStack(spacing: 8) {
            Menu {
                Section("Clusters") {
                    Button("All Clusters") { filter.clusters = [] }
                    ForEach(AnatomyCluster.presentationOrder, id: \.self) { cluster in
                        Toggle(cluster.rawValue, isOn: Binding {
                            filter.clusters.contains(cluster)
                        } set: { isOn in
                            if isOn { filter.clusters.insert(cluster) } else { filter.clusters.remove(cluster) }
                        })
                    }
                }
                Section("Relationships") {
                    Button("All Relationships") { filter.relationshipGroups = [] }
                    ForEach(AnatomyRelationshipType.Group.allCases, id: \.self) { group in
                        Toggle(group.rawValue, isOn: Binding {
                            filter.relationshipGroups.contains(group)
                        } set: { isOn in
                            if isOn { filter.relationshipGroups.insert(group) }
                            else { filter.relationshipGroups.remove(group) }
                        })
                    }
                }
                Section("Also show") {
                    Toggle("Apple System Frameworks", isOn: $filter.includeSystemDependencies)
                    Toggle("Bundle Resources", isOn: $filter.includeResources)
                }
            } label: {
                Label(filter.isNarrowed ? "Filters · On" : "Filters", systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1)
            }
            .menuStyle(.button).buttonStyle(.borderless).fixedSize()

            Picker("Confidence", selection: $filter.minimumConfidence) {
                Text("All Relationships").tag(RelationshipConfidence.unknown)
                Text("Confirmed + Likely").tag(RelationshipConfidence.likely)
                Text("Confirmed Only").tag(RelationshipConfidence.confirmed)
            }
            .labelsHidden().fixedSize()
            .help("Hide relationships resting on weaker evidence")

            if isRunning {
                Button("Sample Now", systemImage: "bolt") { Task { await session.sampleRuntime() } }
                    .buttonStyle(.borderless).labelStyle(.titleAndIcon).font(.callout)
                    .lineLimit(1).fixedSize()
                    .help("Take a fresh sample of the processes, sockets and open files")
            }
            Button("Observations", systemImage: "eye.circle") { showsObservations.toggle() }
                .fixedSize()
                .buttonStyle(.borderless).labelStyle(.iconOnly)
                .help("What the assembled graph shows. Facts, not findings.")
                .popover(isPresented: $showsObservations, arrowEdge: .bottom) { observations }
        }
        .font(.callout)
    }

    private var exportMenu: some View {
        Menu {
            Button("Export as JSON…") { export(.json) }
            Button("Export as Markdown…") { export(.markdown) }
            Button("Export as Graphviz…") { export(.dot) }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.button).buttonStyle(.borderless).labelStyle(.iconOnly).fixedSize()
        .disabled(session.anatomy == nil)
        .help("Write the whole graph out, with its evidence")
    }

    @ViewBuilder
    private var observations: some View {
        let observations = session.anatomy?.observations ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Observations").font(.headline)
                Text("Facts the assembled graph shows. A relationship is not a fault: components signed by another team, shared application groups and JIT entitlements are all ordinary things.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if observations.isEmpty {
                    Text("Nothing to report.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(observations) { observation in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: observation.symbol).foregroundStyle(.secondary)
                            .frame(width: 16).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(observation.title).font(.callout.weight(.medium))
                            Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(observation.source.rawValue).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(16)
        }
        .frame(width: 420, height: 420)
    }

    private func counts(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
    }

    /// What is left when the full sentence does not fit.
    ///
    /// A narrowed view keeps its counts at the cost of the words: the one thing a reader has to
    /// know while a filter is on is that they are not looking at all of it, and dropping the
    /// line entirely — which is what happened before, because narrowing made it longer — hides
    /// exactly that.
    private func briefSummary(_ anatomy: ApplicationAnatomy) -> String {
        guard filter.isNarrowed, let visible else { return summary(anatomy) }
        return "showing \(visible.entities.count) of \(anatomy.entities.count)"
            + " · \(visible.relationships.count) of \(anatomy.relationships.count)"
    }

    private func summary(_ anatomy: ApplicationAnatomy) -> String {
        let entities = anatomy.entities.count
        let relationships = anatomy.relationships.count
        var text = "\(entities) \(entities == 1 ? "entity" : "entities") · \(relationships) \(relationships == 1 ? "relationship" : "relationships")"
        if filter.isNarrowed, let visible {
            text += " · showing \(visible.entities.count) and \(visible.relationships.count)"
        }
        return text
    }

    // MARK: Content

    /// How wide the pane has to be before the inspector is allowed to sit beside the picture.
    ///
    /// The inspector is a fixed column, so on a narrow window it takes its width out of the
    /// picture rather than out of the window. What is left is what the graph is fitted to, and
    /// past a point that fit is a wheel of specks with no room for a label. Below this the
    /// inspector goes underneath instead, where it costs height — which a wheel has more of to
    /// spare than width, and which a scrolling inspector minds less than a drawing does.
    ///
    /// Set where the picture stops being one rather than where it stops being comfortable: a
    /// four-hundred-point wheel still reads, so a window with room for that beside the
    /// inspector is left alone. A laptop screen with both columns of the library open lands
    /// just above this, which is the case this has to not disturb.
    private static let sideBySideWidth: CGFloat = 760
    private static let inspectorWidth: CGFloat = 350

    @ViewBuilder
    private func content(_ anatomy: ApplicationAnatomy) -> some View {
        GeometryReader { pane in
            let stacked = pane.size.width < Self.sideBySideWidth
            // `AnyLayout` rather than an `if` around two stacks: it changes the arrangement
            // without changing the views' identity, so dragging the window across the threshold
            // does not throw away the zoom, the collapsed bands or the scroll position.
            let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                picture(anatomy)
                if mode != .structure {
                    Divider()
                    inspector(anatomy)
                        .frame(width: stacked ? nil : Self.inspectorWidth,
                               height: stacked ? min(300, max(160, pane.size.height * 0.38)) : nil)
                        .background(.background)
                }
            }
            .frame(width: pane.size.width, height: pane.size.height)
        }
    }

    /// The model as a drawing, in whichever shape the reader asked for.
    @ViewBuilder
    private func picture(_ anatomy: ApplicationAnatomy) -> some View {
        switch mode {
        case .tree:
            tree(visible ?? anatomy)
        case .graph:
            RelationshipGraphView(anatomy: visible ?? anatomy,
                                  selectedEntity: $selectedEntity,
                                  selectedRelationship: $selectedRelationship,
                                  focus: { focus($0) })
        case .structure:
            // The bundle diagram, which answers the narrower question of what shape this
            // bundle is. Kept reachable rather than replaced: it is a different question,
            // and it is the one some readers come with.
            if let report {
                AnatomyGraphView(report: report, selectedNodeID: $selectedNodeID)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The outline. Always available, whichever mode is chosen elsewhere, because the picture
    /// must never be the only way to reach a fact.
    ///
    /// The application row opens on sight and everything below it stays closed. That is the
    /// progressive disclosure the feature needs: a reader arriving at a large application should
    /// see what it is made of at the top level, not one collapsed row and not four hundred
    /// entities at once. `OutlineGroup` offers no way to set an initial expansion, which is why
    /// the first level is a `DisclosureGroup` with a binding of its own.
    private func tree(_ anatomy: ApplicationAnatomy) -> some View {
        let nodes = AnatomyTree.build(anatomy)
        return List(selection: Binding {
            selectedEntity
        } set: { value in
            selectedRelationship = nil
            selectedEntity = value
            reveal(value, in: anatomy)
        }) {
            ForEach(nodes) { top in
                if let children = top.children, !children.isEmpty {
                    DisclosureGroup(isExpanded: expansion(of: top)) {
                        OutlineGroup(children, children: \.children) { node in
                            row(node).tag(node.entityID ?? node.id)
                        }
                    } label: {
                        row(top).tag(top.entityID ?? top.id)
                    }
                } else {
                    row(top).tag(top.entityID ?? top.id)
                }
            }
        }
        .overlay {
            if nodes.isEmpty {
                ContentUnavailableView("Nothing Matches", systemImage: "magnifyingglass",
                                       description: Text("No part of this application matches the current search and filters."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Open unless the reader closed it. Only deliberate closures are recorded, so a row that
    /// has never been touched is open and the outline does not start life as a single line.
    private func expansion(of node: AnatomyTree.Node) -> Binding<Bool> {
        Binding {
            !collapsedTopLevel.contains(node.id)
        } set: { isOpen in
            if isOpen { collapsedTopLevel.remove(node.id) } else { collapsedTopLevel.insert(node.id) }
        }
    }

    private func row(_ node: AnatomyTree.Node) -> some View {
        HStack(spacing: 10) {
            Image(systemName: node.symbol).foregroundStyle(.secondary).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(node.title).lineLimit(1)
                    .font(node.role == .application ? .callout.weight(.semibold) : .callout)
                if let subtitle = node.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if node.role == .repeated {
                Image(systemName: "arrow.turn.up.left").font(.caption).foregroundStyle(.tertiary)
                    .help("This appears further up; the outline stops rather than repeating it.")
            }
            if let bytes = node.bytes {
                Text(FileSize.string(bytes))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 72, alignment: .trailing)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if let id = node.entityID {
                Button("Focus on This", systemImage: "scope") { focus(id) }
            }
        }
    }

    @ViewBuilder
    private func inspector(_ anatomy: ApplicationAnatomy) -> some View {
        if let id = selectedRelationship, let relationship = anatomy.relationship(id) {
            AnatomyRelationshipInspector(anatomy: anatomy, relationship: relationship) { entity in
                selectedRelationship = nil
                selectedEntity = entity
                reveal(entity, in: anatomy)
            }
        } else if let id = selectedEntity, let entity = anatomy.entity(id) {
            AnatomyEntityInspector(
                anatomy: anatomy, entity: entity,
                select: { selectedRelationship = nil; selectedEntity = $0; reveal($0, in: anatomy) },
                selectRelationship: { selectedRelationship = $0 },
                focus: { focus($0) },
                reveal: { selectedNodeID = $0 })
        } else {
            ContentUnavailableView {
                Label("Nothing Selected", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("Select a part of the application to see what it is connected to, or a connection to see why App Anatomy believes in it.")
            }
        }
    }

    // MARK: Status

    /// What ran, and what did not.
    ///
    /// Seven analyzer names will not fit across a detail column, and squeezing them makes each
    /// one wrap mid-word into an unreadable stack. What a reader needs from this line is not
    /// the roll-call but the exceptions: when everything ran, one short sentence says so, and
    /// only the analyzers that failed or returned partial results are named. The full roll-call
    /// is still there on hover, and every one of them is in the export.
    private func status(_ anatomy: ApplicationAnatomy) -> some View {
        let incomplete = anatomy.contributions.filter { $0.state != .complete }
        return HStack(spacing: 12) {
            if incomplete.isEmpty {
                Label("\(anatomy.contributions.count) analyzers complete", systemImage: "checkmark.circle")
                    .lineLimit(1)
            } else {
                let complete = anatomy.contributions.count - incomplete.count
                if complete > 0 {
                    Label("\(complete) complete", systemImage: "checkmark.circle").lineLimit(1)
                }
                ForEach(incomplete) { contribution in
                    Label("\(contribution.analyzer.rawValue): \(contribution.state.rawValue)",
                          systemImage: contribution.state.symbol)
                        .foregroundStyle(contribution.state == .failed ? AnyShapeStyle(.orange)
                                         : AnyShapeStyle(.secondary))
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if let stage = session.stage { Text(stage).lineLimit(1) }
            Text("Read-only").fixedSize()
        }
        .labelStyle(.titleAndIcon)
        .font(.caption).foregroundStyle(.secondary)
        .help(rollCall(anatomy))
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.bar)
    }

    private func rollCall(_ anatomy: ApplicationAnatomy) -> String {
        anatomy.contributions.map { contribution in
            let counts = "\(contribution.entityCount) entities, \(contribution.relationshipCount) relationships"
            let issues = contribution.issues.isEmpty ? "" : "\n    " + contribution.issues.joined(separator: "\n    ")
            return "\(contribution.analyzer.rawValue): \(contribution.state.rawValue) — \(counts)\(issues)"
        }
        .joined(separator: "\n")
    }

    // MARK: Actions

    private func focus(_ id: AnatomyEntity.ID) {
        filter.focus = id
        selectedEntity = id
        selectedRelationship = nil
    }

    /// Honours a waiting request from another pane, if it can be honoured yet.
    ///
    /// Cleared on success, and cleared once assembly has finished without finding what was
    /// asked for — at that point the thing is genuinely not in the graph, and a request left
    /// waiting would be answered later against a different application.
    private func honourPendingFocus() {
        guard let request = store.anatomyFocus else { return }
        guard let anatomy = session.anatomy else { return }
        if let entity = request.resolve(in: anatomy) {
            filter = AnatomyFilter.default
            filter.focus = entity.id
            filter.depth = request.depth
            selectedEntity = entity.id
            selectedRelationship = nil
            mode = request.preferredMode
            store.anatomyFocus = nil
        } else if !session.isAssembling {
            store.anatomyFocus = nil
        }
    }

    /// Keeps the rest of the app's component selection in step with this one.
    ///
    /// The Contents list, the Components list, the process list and the bundle diagram all
    /// address components by the same bundle-relative id. An entity that has one is therefore
    /// the same thing they are showing, and selecting it here should select it there.
    private func reveal(_ id: AnatomyEntity.ID?, in anatomy: ApplicationAnatomy) {
        guard let id, let componentID = anatomy.entity(id)?.componentID, componentID != "." else { return }
        selectedNodeID = componentID
    }

    private func export(_ format: SignatureCommandLine.Format) {
        guard let anatomy = session.anatomy else { return }
        let panel = NSSavePanel()
        let name = anatomy.application.name.replacingOccurrences(of: " ", with: "-")
        switch format {
        case .json:
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "\(name)-anatomy.json"
        case .markdown:
            panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
            panel.nameFieldStringValue = "\(name)-anatomy.md"
        case .dot, .text:
            panel.allowedContentTypes = [UTType(filenameExtension: "dot") ?? .plainText]
            panel.nameFieldStringValue = "\(name)-anatomy.dot"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let text: String
        switch format {
        case .json: text = ApplicationAnatomyExport.json(anatomy)
        case .markdown: text = ApplicationAnatomyExport.markdown(anatomy)
        case .dot, .text: text = ApplicationAnatomyExport.graphviz(anatomy)
        }
        do { try text.write(to: url, atomically: true, encoding: .utf8) }
        catch { exportFailure = error.localizedDescription }
    }
}
