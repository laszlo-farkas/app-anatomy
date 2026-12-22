import AppKit
import SwiftUI

/// What an application is entitled to do, and — just as deliberately — what none of that proves.
///
/// The layout exists to stop one particular misreading. "Apple Events: Allowed" is a capability
/// the signature carries; it is not a permission the person using this Mac granted, and it is not
/// evidence that the application has ever controlled anything. So the pane opens on capabilities
/// in plain words, keeps the key and the raw value one disclosure away, and says out loud where a
/// capability stops and a permission begins.
///
/// The component picker is not a detail. An application's entitlements are not one answer: a
/// sandboxed app can ship an unsandboxed XPC service, and a reader who is only ever shown the
/// outer signature is being told something incomplete. Every screen here belongs to one
/// component, and the Components and Shared sections exist to make the differences between them
/// visible.
///
/// There is no score and no red. The vocabulary is Enabled, Disabled, Present, Not Present,
/// Configured and Unknown — never Safe, never Dangerous.
struct EntitlementsView: View {
    let application: InstalledApplication?
    let signature: CodeSignature?
    let session: EntitlementsSession
    /// Takes the reader back to the Code Signature section, which is where these came from.
    var showCodeSignature: (() -> Void)?
    var downloaded = false
    var downloadedInspection: EntitlementsInspection? = nil

    @Environment(ApplicationStore.self) private var store

    enum Section: String, CaseIterable {
        case overview = "Overview", capabilities = "Capabilities", components = "Components"
        case shared = "Shared", advanced = "Advanced"
    }

    /// The cross-cutting views of one component's entitlements, as filters rather than as
    /// categories. Security relevance is a property of a capability and not a place to put it:
    /// filing JIT away from Hardened Runtime would take it out of the context that explains it.
    enum Filter: String, CaseIterable {
        case all = "All"
        case requested = "Requested"
        case securityRelevant = "Security Relevant"
        case sandbox = "Sandbox"
        case network = "Network"
        case files = "Files"
        case system = "System"
        case unknown = "Unknown"

        func accepts(_ entitlement: InspectedEntitlement) -> Bool {
            switch self {
            case .all: true
            case .requested: entitlement.state.isRequested
            case .securityRelevant: entitlement.securityRelevant
            case .sandbox: entitlement.category == .sandbox || entitlement.category == .appGroups
            case .network: entitlement.category == .network
            case .files: entitlement.category == .fileAccess
            case .system: entitlement.category == .systemExtensions || entitlement.category == .hardenedRuntime
            case .unknown: !entitlement.isKnown
            }
        }
    }

    @State private var section: Section = .overview
    @State private var selectedComponent: String = "."
    @State private var filter: Filter = .all
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var comparison: EntitlementsComparison?
    @State private var notice: String?

    var body: some View {
        Group {
            if let inspection = downloaded ? downloadedInspection : session.inspection {
                VStack(alignment: .leading, spacing: 0) {
                    header(inspection)
                    Divider()
                    Picker("Section", selection: $section) {
                        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    Divider()
                    content(inspection)
                    Divider()
                    footer(inspection)
                }
            } else if session.isInspecting {
                ProgressView("Reading entitlements…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Entitlements Unavailable", systemImage: "key.horizontal",
                                       description: Text(downloaded ? "Verified signature metadata is unavailable for this downloaded copy." : (session.failure ?? "Inspect the application again to retry.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: Binding(get: { comparison != nil }, set: { if !$0 { comparison = nil } })) {
            if let comparison { comparisonSheet(comparison) }
        }
        .task(id: "\(application?.id.path ?? "downloaded"):\(signature == nil ? "unsigned" : "signed")") {
            if !downloaded, let application { await session.inspect(application.url, signature: signature) }
        }
    }

    /// The component being read, falling back to the application itself when a selection is
    /// stale because another application was chosen.
    private func current(_ inspection: EntitlementsInspection) -> EntitlementsComponent? {
        inspection.component(selectedComponent) ?? inspection.main
    }

    // MARK: - Chrome

    private func header(_ inspection: EntitlementsInspection) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "key.horizontal").font(.title2).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(inspection.name).font(.headline)
                Text("\(inspection.summary.totalEntitlements) entitlement\(inspection.summary.totalEntitlements == 1 ? "" : "s") across \(inspection.summary.components) signed component\(inspection.summary.components == 1 ? "" : "s")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            componentPicker(inspection)
            if !downloaded { exportMenu(inspection) }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    @ViewBuilder
    private func componentPicker(_ inspection: EntitlementsInspection) -> some View {
        if inspection.components.count > 1 {
            // A Menu rather than a Picker, because a menu Picker sizes itself to its widest
            // item and a component path is `Contents/PlugIns/Something.appex/Contents/...`.
            // That stretched the control across the header and squeezed its own label until it
            // hyphenated. The button shows the component's own name; the menu carries the path.
            Menu {
                ForEach(inspection.components) { component in
                    Button {
                        selectedComponent = component.path
                    } label: {
                        Text(component.isMain ? component.name : component.path)
                    }
                }
            } label: {
                Label(current(inspection)?.shortName ?? "Component", systemImage: "square.on.square")
            }
            .menuStyle(.button).buttonStyle(.glass).fixedSize()
            .accessibilityLabel("Component")
            .help("Entitlements differ between the parts of an application. This chooses which part the Overview and Capabilities sections describe.")
        }
    }

    private func exportMenu(_ inspection: EntitlementsInspection) -> some View {
        Menu {
            Button("Copy Summary") { copy(EntitlementsExport.summary(inspection)) }
            Button("Copy as Markdown") { copy(EntitlementsExport.markdown(inspection)) }
            Button("Copy as JSON") {
                do { copy(try EntitlementsExport.json(inspection)) }
                catch { notice = "The report could not be encoded: \(error.localizedDescription)" }
            }
            if let component = current(inspection) {
                Button("Copy as Property List") { copy(EntitlementsExport.plist(component)) }
            }
            Divider()
            Button("Export JSON…") {
                save(suggested: "\(inspection.name)-entitlements.json") { try EntitlementsExport.json(inspection) }
            }
            Button("Export Markdown…") {
                save(suggested: "\(inspection.name)-entitlements.md") { EntitlementsExport.markdown(inspection) }
            }
            Divider()
            Button("Compare With Another Build…") { compare(inspection) }
        } label: {
            Label("Export", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.borderlessButton).fixedSize()
    }

    private func footer(_ inspection: EntitlementsInspection) -> some View {
        HStack(spacing: 10) {
            Text("Read \(inspection.inspectedAt.formatted(date: .abbreviated, time: .standard))")
            if inspection.truncated { Text("· partial, the component scan reached its ceiling") }
            // Said rather than silently dropped: the scan was narrowed, and here is by how much.
            if !inspection.nonCodeComponents.isEmpty {
                let count = inspection.nonCodeComponents.count
                Text("· \(count) resource-only component\(count == 1 ? "" : "s") not inspected")
                    .help("Entitlements are sealed into a code signature. A component that bears no executable has none to carry, so it is not asked.")
            }
            if let notice {
                Text(notice)
                Button("Dismiss") { self.notice = nil }.buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
            Text("Capabilities, not permissions · read-only")
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.bar)
    }

    @ViewBuilder
    private func content(_ inspection: EntitlementsInspection) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch section {
                case .overview: overview(inspection)
                case .capabilities: capabilities(inspection)
                case .components: components(inspection)
                case .shared: shared(inspection)
                case .advanced: advanced(inspection)
                }
            }
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 210))
            .textSelection(.enabled)
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Overview

    @ViewBuilder
    private func overview(_ inspection: EntitlementsInspection) -> some View {
        Text("An entitlement is a capability sealed into a code signature. It is not a permission the person using this Mac granted, and it is not a record of anything the application did.")
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if let component = current(inspection) {
            headline(component, in: inspection)
            if !component.wasRead || component.entitlements.isEmpty {
                determinationNote(component)
            }
            sandbox(component)
            fileAccess(component)
            runtimeSecurity(component)
            automation(component, in: inspection)
            sharedResources(component, in: inspection)
            systemCapabilities(component)
            iCloud(component)
            identifiers(component, in: inspection)
        }
        observations(inspection)
        issues(inspection)
    }

    /// §2: the capabilities a reader arrives for, before any plist key.
    private func headline(_ component: EntitlementsComponent, in inspection: EntitlementsInspection) -> some View {
        let overview = component.overview
        return GroupBox("Entitlements") {
            VStack(alignment: .leading, spacing: 12) {
                stateRow("App Sandbox", overview.sandbox)
                stateRow("Network Client", overview.networkClient, yes: "Allowed", no: "Not Allowed")
                stateRow("Network Server", overview.networkServer, yes: "Allowed", no: "Not Allowed")
                LabeledContent("User Selected Files", value: overview.userSelectedFiles)
                LabeledContent("Application Groups", value: "\(overview.applicationGroups)")
                LabeledContent("Keychain Groups", value: "\(overview.keychainGroups)")
                stateRow("Apple Events", overview.appleEvents, yes: "Allowed", no: "Not Allowed")
                LabeledContent("Hardened Runtime Exceptions", value: "\(overview.hardenedRuntimeExceptions)")
                LabeledContent("Temporary Exceptions", value: "\(overview.temporaryExceptions)")
                LabeledContent("Total Entitlements", value: "\(overview.total)")
                Text("Counts and states, never a score. Whether a capability matters depends entirely on what the application is: JIT is ordinary in a browser and unexpected in a calculator, and only a person can tell which they are looking at.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let showCodeSignature {
                    Button("View Code Signature", systemImage: "signature") { showCodeSignature() }
                        .buttonStyle(.link).font(.callout)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// §70: what could not be read, said as itself rather than as "no entitlements".
    ///
    /// Two different sentences live here and they used to share one. A component that was read
    /// and carries nothing has an answer; one whose signature could not be examined has none,
    /// and only the second is drawn through `AbsenceLabel`, which words every absence in the
    /// application the same way.
    @ViewBuilder
    private func determinationNote(_ component: EntitlementsComponent) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                if let absence = component.determination.absence {
                    AbsenceLabel(absence: absence)
                } else {
                    Label("No Entitlements", systemImage: "checkmark.seal")
                        .font(.callout.weight(.medium))
                    Text("The signature was read and carries no entitlements. That is a complete answer, not a gap.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let issue = component.issue {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// §7: what the sandbox was shaped to allow, and only where there is a sandbox.
    @ViewBuilder
    private func sandbox(_ component: EntitlementsComponent) -> some View {
        let profile = component.sandboxProfile()
        GroupBox("Sandbox") {
            VStack(alignment: .leading, spacing: 12) {
                stateRow("App Sandbox", profile.enabled)
                if profile.inherited {
                    LabeledContent("Inherited", value: "Yes")
                    Text("The process inherits the sandbox of whatever launched it rather than carrying one of its own. Usual for XPC services and helper tools.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if profile.enabled.isRequested || profile.inherited {
                    Divider()
                    LabeledContent("Network", value: networkPhrase(profile))
                    LabeledContent("Application Groups", value: profile.applicationGroups.isEmpty
                                   ? "None" : "\(profile.applicationGroups.count)")
                    LabeledContent("Keychain Groups", value: profile.keychainGroups.isEmpty
                                   ? "None" : "\(profile.keychainGroups.count)")
                    Divider()
                    ForEach(profile.devices) { grant in
                        LabeledContent(grant.name, value: grant.access)
                    }
                } else {
                    Text("The code is not sandboxed, so the file and device entitlements below grant nothing. Running outside the sandbox is ordinary for software distributed outside the Mac App Store, and is not a fault.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func networkPhrase(_ profile: SandboxProfile) -> String {
        switch (profile.networkClient.isRequested, profile.networkServer.isRequested) {
        case (true, true): "Client and server allowed"
        case (true, false): "Client allowed"
        case (false, true): "Server allowed"
        case (false, false): "Not allowed"
        }
    }

    /// §9 and §10: what the sandbox reaches on disk, and the exceptions that go further.
    @ViewBuilder
    private func fileAccess(_ component: EntitlementsComponent) -> some View {
        let profile = component.sandboxProfile()
        let exceptions = component.entitlements.filter {
            $0.key.hasPrefix(EntitlementCatalog.temporaryExceptionPrefix) && $0.state.isRequested
        }
        GroupBox("File Access") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(profile.fileAccess) { grant in
                    LabeledContent(grant.name, value: grant.access)
                }
                if !exceptions.isEmpty {
                    Divider()
                    Text("Temporary Sandbox Exception · Present").font(.callout.weight(.medium))
                    ForEach(exceptions) { exception in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(exception.displayName).font(.callout)
                            ForEach(exception.values, id: \.self) { value in
                                Text(value).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            if exception.values.isEmpty {
                                Text(exception.rawDisplay).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Text(exception.key).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("A temporary exception widens the sandbox beyond what the ordinary entitlements allow. Apple asks developers to justify these, and many are justified — this says one is present, not that it should not be.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// §19: the exceptions inside the runtime context that explains them.
    private func runtimeSecurity(_ component: EntitlementsComponent) -> some View {
        let profile = component.hardenedRuntimeProfile
        return GroupBox("Runtime Security") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Hardened Runtime", value: profile.enabled.rawValue)
                Text(profile.summary).font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(profile.exceptions) { exception in
                    LabeledContent(exception.displayName) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(exception.state == .notPresent ? "Not Requested" : exception.state.rawValue)
                            if exception.isRequested {
                                Text(exception.meaning).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                Text("An exception relaxes one protection the Hardened Runtime would otherwise apply. Each of these is ordinary in some kind of software and unexpected in others; none of them is a fault on its own.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// §15 and §16: the line between a capability and a permission, drawn on screen.
    @ViewBuilder
    private func automation(_ component: EntitlementsComponent, in inspection: EntitlementsInspection) -> some View {
        let targets = component.strings(EntitlementCatalog.appleEventsExceptionKey)
        if component.state(of: EntitlementCatalog.appleEventsKey).isRequested || !targets.isEmpty {
            GroupBox("Automation") {
                VStack(alignment: .leading, spacing: 12) {
                    stateRow("Apple Events Entitlement", component.state(of: EntitlementCatalog.appleEventsKey),
                             yes: "Allowed", no: "Not Allowed")
                    LabeledContent("Automation Permission", value: "Unknown")
                    Text("These are two different things. The entitlement means the application may *ask* to control other applications; the permission is a decision the person using this Mac makes, and macOS offers no supported way for one application to read another's. App Anatomy does not guess at it.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !targets.isEmpty {
                        Divider()
                        Text("Named Targets").font(.callout.weight(.medium))
                        ForEach(targets, id: \.self) { target in
                            Text(target).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// §11 and §13: the identifiers that tie components together and point at folders on disk.
    @ViewBuilder
    private func sharedResources(_ component: EntitlementsComponent,
                                 in inspection: EntitlementsInspection) -> some View {
        let groups = component.strings(EntitlementCatalog.applicationGroupsKey)
        let keychain = component.strings(EntitlementCatalog.keychainGroupsKey)
        if !groups.isEmpty || !keychain.isEmpty {
            GroupBox("Shared Resources") {
                VStack(alignment: .leading, spacing: 12) {
                    if !groups.isEmpty {
                        Text("Application Groups · \(groups.count)").font(.callout.weight(.medium))
                        ForEach(groups, id: \.self) { group in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group).font(.callout.monospaced())
                                Text("~/Library/Group Containers/\(group)")
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("A group entitlement names a container this code shares with other code signed by the same team. It is what lets the Uninstall inspector prove that such a folder belongs to this application rather than merely resembling it.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if !keychain.isEmpty {
                        Divider()
                        Text("Keychain Access Groups · \(keychain.count)").font(.callout.weight(.medium))
                        ForEach(keychain, id: \.self) { group in
                            Text(group).font(.callout.monospaced())
                        }
                        Text("Code from the same team naming the same group can read and write the same keychain items. App Anatomy reads the group names from the signature and nothing else: it does not open the keychain, and it never offers to remove anything from it.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// §21 to §23: capabilities that extend the system rather than the application.
    @ViewBuilder
    private func systemCapabilities(_ component: EntitlementsComponent) -> some View {
        let capabilities = component.systemCapabilities
        if capabilities.hasAny {
            GroupBox("System Capabilities") {
                VStack(alignment: .leading, spacing: 12) {
                    stateRow("System Extension Install", capabilities.systemExtensionInstall)
                    stateRow("Endpoint Security", capabilities.endpointSecurity)
                    stateRow("Network Extension", capabilities.networkExtension)
                    if !capabilities.networkExtensionTypes.isEmpty {
                        LabeledContent("Provider Types") {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(capabilities.networkExtensionTypes.enumerated()), id: \.offset) { index, type in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(type)
                                        if index < capabilities.networkExtensionRawTypes.count,
                                           capabilities.networkExtensionRawTypes[index] != type {
                                            Text(capabilities.networkExtensionRawTypes[index])
                                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    stateRow("DriverKit", capabilities.driverKit)
                    if !capabilities.driverKitFamilies.isEmpty {
                        LabeledContent("Driver Families", value: capabilities.driverKitFamilies.joined(separator: ", "))
                    }
                    stateRow("Virtualization", capabilities.virtualization)
                    Text("Apple grants several of these individually, and a system extension still asks the person for approval before it runs. Carrying one of these entitlements is not evidence that the application uses the capability.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// §24 to §26: how iCloud was configured, without asking iCloud anything.
    @ViewBuilder
    private func iCloud(_ component: EntitlementsComponent) -> some View {
        let configuration = component.iCloud
        if configuration.hasAny {
            GroupBox("iCloud") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("State", value: configuration.state.rawValue)
                    if !configuration.containers.isEmpty {
                        LabeledContent("Containers", value: configuration.containers.joined(separator: "\n"))
                    }
                    if !configuration.documentContainers.isEmpty {
                        LabeledContent("Document Containers",
                                       value: configuration.documentContainers.joined(separator: "\n"))
                    }
                    if !configuration.services.isEmpty {
                        LabeledContent("Services", value: configuration.services.joined(separator: ", "))
                    }
                    if let store = configuration.keyValueStore {
                        LabeledContent("Key-Value Store", value: store)
                    }
                    if let environment = configuration.environment {
                        LabeledContent("Environment", value: environment)
                    }
                    Text("This is the configuration the signature carries. Nothing here contacts iCloud, reads an account, or establishes that anything was ever stored.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// §28 to §31: the identifiers provisioning gave this code, broken into their parts.
    @ViewBuilder
    private func identifiers(_ component: EntitlementsComponent,
                             in inspection: EntitlementsInspection) -> some View {
        let identifiers = component.identifiers(signatureTeam: inspection.signatureTeamIdentifier)
        if identifiers.hasAny {
            GroupBox("Identity") {
                VStack(alignment: .leading, spacing: 12) {
                    if let application = identifiers.applicationIdentifier {
                        LabeledContent("Application Identifier", value: application)
                    }
                    if let prefix = identifiers.teamPrefix {
                        LabeledContent("Team Prefix", value: prefix)
                    }
                    if let bundle = identifiers.bundleIdentifier {
                        LabeledContent("Bundle Identifier", value: bundle)
                    }
                    if let team = identifiers.teamIdentifier {
                        LabeledContent("Developer Team", value: team)
                    }
                    if let signature = identifiers.signatureTeamIdentifier {
                        LabeledContent("Signature Team", value: signature)
                    }
                    if identifiers.teamIdentifiersDiffer {
                        Text("The signature and the entitlements name different teams. Provisioning and signing are separate steps and there are legitimate reasons for them to differ; this states the difference and not what it means.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let push = identifiers.pushEnvironment {
                        LabeledContent("Push Notifications", value: push)
                    }
                    if !identifiers.associatedDomains.isEmpty {
                        LabeledContent("Associated Domains",
                                       value: identifiers.associatedDomains.joined(separator: "\n"))
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// §42: statements with their evidence, never findings.
    @ViewBuilder
    private func observations(_ inspection: EntitlementsInspection) -> some View {
        if !inspection.observations.isEmpty {
            GroupBox("Observations") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(inspection.observations) { observation in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: observation.symbol).foregroundStyle(.secondary)
                                .frame(width: 16).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(observation.title).font(.callout.weight(.medium))
                                Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let component = observation.component, component != "." {
                                    Text(component).font(.caption.monospaced()).foregroundStyle(.tertiary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("An observation is not a vulnerability. Each line states something that is true of this signature, with the evidence beside it, and leaves the judgement where it belongs.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func issues(_ inspection: EntitlementsInspection) -> some View {
        if !inspection.issues.isEmpty {
            GroupBox("Not Established") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(inspection.issues, id: \.self) { issue in
                        Label(issue, systemImage: "questionmark.circle").font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Nothing is claimed about these in either direction.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Capabilities

    /// §45 and §46: the whole list, searchable and filtered, grouped by category.
    @ViewBuilder
    private func capabilities(_ inspection: EntitlementsInspection) -> some View {
        if let component = current(inspection) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search entitlements", text: $query)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu).fixedSize()
                Spacer(minLength: 0)
            }

            let rows = component.entitlements.filter { filter.accepts($0) && $0.matches(query) }
            if rows.isEmpty {
                ContentUnavailableView(
                    component.wasRead ? (component.entitlements.isEmpty ? "No Entitlements" : "No Matches")
                        : component.determination.absence?.label ?? "Not Read",
                    systemImage: component.determination.absence?.reason.symbol ?? "checkmark.seal",
                    description: Text(component.determination.absence?.explanation
                                      ?? (component.entitlements.isEmpty
                                          ? "The signature was read and carries no entitlements."
                                          : "No entitlement in this component matches that search and filter.")))
                    .frame(maxWidth: .infinity)
            } else {
                ForEach(EntitlementCategory.allCases.filter { category in
                    rows.contains { $0.category == category }
                }, id: \.self) { category in
                    categoryBox(category, rows: rows.filter { $0.category == category })
                }
            }
        }
    }

    private func categoryBox(_ category: EntitlementCategory, rows: [InspectedEntitlement]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: category.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(category.rawValue).font(.headline)
                    Text("\(rows.count)").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                Text(category.explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 4)
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, entitlement in
                    if index > 0 { Divider() }
                    entitlementRow(entitlement)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// §4 and §44: the interpretation first, the key and the raw value one disclosure away.
    private func entitlementRow(_ entitlement: InspectedEntitlement) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(entitlement.id) },
            set: { if $0 { expanded.insert(entitlement.id) } else { expanded.remove(entitlement.id) } }
        )) {
            entitlementDetail(entitlement).padding(.top, 8).padding(.leading, 2).padding(.bottom, 10)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: entitlement.state.symbol).foregroundStyle(.secondary)
                    .frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entitlement.displayName).font(.callout)
                    Text(entitlement.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(entitlement.state.rawValue).font(.callout)
                    if entitlement.securityRelevant {
                        Text("Security relevant").font(.caption).foregroundStyle(.secondary)
                    } else if !entitlement.isKnown {
                        Text(entitlement.classification.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .fixedSize()
            }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(entitlement.displayName), \(entitlement.state.rawValue), \(entitlement.key)")
        }
        .contextMenu {
            Button("Copy Key") { copy(entitlement.key) }
            Button("Copy Value") { copy(entitlement.rawDisplay) }
            Button("Copy as JSON") {
                do { copy(try EntitlementsExport.json(entitlement)) }
                catch { notice = "That entitlement could not be encoded: \(error.localizedDescription)" }
            }
        }
    }

    private func entitlementDetail(_ entitlement: InspectedEntitlement) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let meaning = entitlement.meaning {
                labelled("Meaning", meaning)
            } else {
                labelled("Meaning", "This build has no entry for this key, so nothing is claimed about what it means. The raw value is shown below.")
            }
            if let context = entitlement.securityContext {
                labelled("Security Context", context)
            }
            if let mismatch = entitlement.valueMismatch {
                labelled("Value", mismatch)
            }
            Divider()
            LabeledContent("Key") {
                Text(entitlement.key).font(.caption.monospaced()).textSelection(.enabled)
            }
            LabeledContent("Raw Value") {
                PlistValueTree(value: entitlement.value)
            }
            LabeledContent("Value Type", value: entitlement.valueKind)
            LabeledContent("State", value: entitlement.state.rawValue)
            LabeledContent("Classification") {
                VStack(alignment: .leading, spacing: 2) {
                    Label(entitlement.classification.rawValue, systemImage: entitlement.classification.symbol)
                        .labelStyle(.titleAndIcon)
                    Text(entitlement.classification.basis).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            LabeledContent("Evidence") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entitlement.evidence.detail)
                    Text("Source: \(entitlement.evidence.source.rawValue)").foregroundStyle(.secondary)
                    Text("Component: \(entitlement.component == "." ? "the application itself" : entitlement.component)")
                        .foregroundStyle(.secondary)
                }
            }
            if let documentation = entitlement.documentation, let url = URL(string: documentation) {
                Link("Learn More at developer.apple.com", destination: url).font(.caption)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func labelled(_ label: String, _ text: String) -> some View {
        LabeledContent(label) {
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Components

    /// §38: what each part of the application is entitled to, and how to compare two of them.
    @ViewBuilder
    private func components(_ inspection: EntitlementsInspection) -> some View {
        Text("An application's entitlements are not one answer. Each separately signed component carries its own, and the interesting cases are the ones where they differ.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        GroupBox("Signed Components") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(inspection.components.enumerated()), id: \.element.id) { index, component in
                    if index > 0 { Divider() }
                    componentRow(component, in: inspection)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func componentRow(_ component: EntitlementsComponent,
                              in inspection: EntitlementsInspection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: component.kind.symbol).foregroundStyle(.secondary)
                .frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(component.isMain ? component.name : component.path).font(.callout)
                Text("\(component.kind.rawValue) · Entitlements \(component.summary) · Sandbox \(component.state(of: EntitlementCatalog.sandboxKey).rawValue.lowercased()) · Hardened Runtime \(component.hardenedRuntime.rawValue.lowercased())")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text("\(component.entitlements.count)").font(.callout).foregroundStyle(.secondary)
            Menu {
                Button("Show Capabilities") {
                    selectedComponent = component.path
                    section = .capabilities
                }
                if let main = inspection.main, main.path != component.path {
                    Button("Compare With \(main.name)") {
                        comparison = EntitlementsComparison.between(
                            main, component,
                            leftName: main.name, rightName: component.path)
                    }
                }
                Button("Copy as Property List") { copy(EntitlementsExport.plist(component)) }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).fixedSize().labelStyle(.iconOnly)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Shared

    /// §40 and §41: the cross-component map — who shares what with whom, and what it proves.
    @ViewBuilder
    private func shared(_ inspection: EntitlementsInspection) -> some View {
        Text("An identifier named by two components is a relationship between them, established from the signature rather than inferred from a name.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

        if inspection.relationships.isEmpty {
            ContentUnavailableView("No Shared Identifiers", systemImage: "square.stack.3d.down.right",
                                   description: Text("No component names an application group, keychain group, iCloud container or provisioning identifier."))
                .frame(maxWidth: .infinity)
        } else {
            ForEach(EntitlementRelationship.Kind.allKinds, id: \.self) { kind in
                let rows = inspection.relationships.filter { $0.kind == kind }
                if !rows.isEmpty { relationshipBox(kind, rows: rows, in: inspection) }
            }
        }
    }

    private func relationshipBox(_ kind: EntitlementRelationship.Kind,
                                 rows: [EntitlementRelationship],
                                 in inspection: EntitlementsInspection) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: kind.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(kind.rawValue).font(.headline)
                    Spacer(minLength: 0)
                }
                Text(kind.meaning).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(rows) { relationship in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(relationship.identifier).font(.callout.monospaced())
                            if relationship.isShared {
                                Text("Shared by \(relationship.members.count)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            // A shared identifier read as a shape: the group in the middle and
                            // everything that names it around it, which is what the question
                            // "who else is in this group?" is actually asking.
                            if !downloaded, let type = Self.anatomyType(of: kind) {
                                Button("Show Members", systemImage: "point.3.connected.trianglepath.dotted") {
                                    store.showInAnatomy(.members(of: relationship.identifier, type: type))
                                }
                                .buttonStyle(.link).font(.caption).labelStyle(.titleAndIcon)
                            }
                        }
                        ForEach(relationship.members, id: \.self) { member in
                            Text("· \(member == "." ? inspection.name : member)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Evidence: \(relationship.entitlementKey)")
                            .font(.caption.monospaced()).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if kind == .keychainGroup {
                    Text("A shared keychain group is a relationship and nothing more. App Anatomy never reads, offers to remove, or reasons about the items inside a keychain.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The kinds of shared identifier the anatomy models as entities of their own.
    ///
    /// A team prefix and an identifier namespace are properties of a name rather than things
    /// macOS grants access to, so there is nothing to focus on and no button offered.
    private static func anatomyType(of kind: EntitlementRelationship.Kind) -> AnatomyEntityType? {
        switch kind {
        case .applicationGroup: .applicationGroup
        case .keychainGroup: .keychainGroup
        case .iCloudContainer: .iCloudContainer
        case .teamPrefix, .identifierNamespace: nil
        }
    }

    // MARK: - Advanced

    /// §47: the property list as it was sealed, for a reader who wants the bytes.
    @ViewBuilder
    private func advanced(_ inspection: EntitlementsInspection) -> some View {
        if let component = current(inspection) {
            GroupBox("Source") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Read From", value: EntitlementEvidence.Source.codeSignature.rawValue)
                    LabeledContent("Component", value: component.isMain ? component.name : component.path)
                    LabeledContent("Entitlements", value: component.summary)
                    if let team = component.teamIdentifier {
                        LabeledContent("Signature Team", value: team)
                    }
                    Text("These are the entitlements sealed into the code signature. They are not Info.plist keys: a usage description such as NSCameraUsageDescription is a privacy *declaration* the developer wrote, and it is a different kind of thing entirely. The Privacy section keeps those apart.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let showCodeSignature {
                        Button("View Code Signature", systemImage: "signature") { showCodeSignature() }
                            .buttonStyle(.link).font(.callout)
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("Raw Entitlements") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("\(component.entitlements.count) key\(component.entitlements.count == 1 ? "" : "s")")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Copy as Property List") { copy(EntitlementsExport.plist(component)) }
                            .buttonStyle(.link).font(.caption)
                        if component.rawEntitlements != nil {
                            Button("Copy as Sealed XML") { copy(component.rawEntitlements ?? "") }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                    ForEach(component.entitlements.sorted { $0.key < $1.key }) { entitlement in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entitlement.key).font(.caption.monospaced())
                            PlistValueTree(value: entitlement.value).padding(.leading, 14)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // §12: an absence never renders as an empty dictionary. A reader looking at
                    // the sealed bytes must not be shown "{}" for something nobody could read.
                    if let absence = component.determination.absence {
                        AbsenceLabel(absence: absence)
                    } else if component.entitlements.isEmpty {
                        Text("The signature was read and carries no entitlements.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }

            if !inspection.unknownEntitlements.isEmpty {
                unknownBox(inspection)
            }
        }
    }

    /// §34: the keys this build has no entry for, kept rather than hidden.
    private func unknownBox(_ inspection: EntitlementsInspection) -> some View {
        GroupBox("Entitlements With No Catalog Entry") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(inspection.unknownEntitlements) { entitlement in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entitlement.key).font(.caption.monospaced())
                        Text("\(entitlement.classification.rawValue) · \(entitlement.state.rawValue) · \(entitlement.component == "." ? inspection.name : entitlement.component)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(entitlement.rawDisplay).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Apple adds entitlements every year. A key this build has not been taught about is shown with its raw value rather than dropped, so a capability newer than App Anatomy is still visible.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Comparison sheet

    private func comparisonSheet(_ comparison: EntitlementsComparison) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Entitlement Changes").font(.headline)
                    Text("\(comparison.leftName) → \(comparison.rightName)")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Copy as Markdown") { copy(EntitlementsExport.markdown(comparison)) }
                    .buttonStyle(.glass)
                Button("Done") { self.comparison = nil }.buttonStyle(.glassProminent)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !comparison.hasDifferences {
                        ContentUnavailableView("No Differences", systemImage: "equal.circle",
                                               description: Text("The two carry the same entitlements."))
                            .frame(maxWidth: .infinity)
                    } else {
                        changeBox("Capabilities", comparison.capabilityChanges.filter { $0.kind != .unchanged },
                                  left: comparison.leftName, right: comparison.rightName)
                        changeBox("Entitlements", comparison.added + comparison.removed + comparison.changed,
                                  left: comparison.leftName, right: comparison.rightName)
                        changeBox("Shared Identifiers", comparison.sharedResourceChanges,
                                  left: comparison.leftName, right: comparison.rightName)
                        changeBox("Components", comparison.componentChanges,
                                  left: comparison.leftName, right: comparison.rightName)
                        if !comparison.observations.isEmpty {
                            GroupBox("Observations") {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(comparison.observations) { observation in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(observation.title).font(.callout.weight(.medium))
                                            Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                .labeledContentStyle(InspectionFieldStyle(labelWidth: 210))
                .textSelection(.enabled)
                .padding(20)
            }
        }
        .frame(minWidth: 620, minHeight: 480)
    }

    @ViewBuilder
    private func changeBox(_ title: String, _ rows: [EntitlementsComparison.Change],
                           left: String, right: String) -> some View {
        if !rows.isEmpty {
            GroupBox(title) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: row.kind.symbol).foregroundStyle(.secondary)
                                .frame(width: 16).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.field).font(.callout)
                                Text("\(left): \(row.before ?? "none")  ·  \(right): \(row.after ?? "none")")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            Text(row.kind.rawValue).font(.caption).foregroundStyle(.secondary).fixedSize()
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("Added, removed and changed — never better or worse. A new entitlement has a reason behind it, and this says what moved rather than whether it should have.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Small pieces

    private func stateRow(_ label: String, _ state: EntitlementState,
                          yes: String? = nil, no: String? = nil) -> some View {
        LabeledContent(label) {
            switch state {
            case .enabled: Text(yes ?? "Enabled")
            case .disabled: Text(no ?? "Disabled")
            case .notPresent: Text(no ?? "Not Present")
            default: Text(state.rawValue)
            }
        }
    }

    private func compare(_ inspection: EntitlementsInspection) {
        guard !downloaded else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose another build of this application to compare its entitlements with."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let other = try EntitlementsAnalyzer().inspect(at: url)
            comparison = EntitlementsComparison.between(inspection, other)
        } catch {
            notice = "That build could not be read: \(error.localizedDescription)"
        }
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
}

// MARK: - Raw values

/// One property list value, drawn as the tree it is.
///
/// A flattened `a, b, c` is fine for a list of group names and wrong for a DriverKit matching
/// dictionary, where the structure is the information. Keys are monospaced and values are
/// distinguished by weight rather than by colour, so the shape survives both appearances and
/// anybody who cannot rely on hue.
struct PlistValueTree: View {
    let value: PlistValue
    var depth = 0

    var body: some View {
        switch value {
        case .array(let values):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, element in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
                        PlistValueTree(value: element, depth: depth + 1)
                    }
                }
                if values.isEmpty { Text("Empty list").foregroundStyle(.secondary) }
            }
        case .dictionary(let values):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(values.keys.sorted(), id: \.self) { key in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(key).font(.caption.monospaced()).foregroundStyle(.secondary)
                        PlistValueTree(value: values[key]!, depth: depth + 1)
                    }
                }
                if values.isEmpty { Text("Empty dictionary").foregroundStyle(.secondary) }
            }
        case .boolean(let flag):
            Text(flag ? "true" : "false").font(.caption.monospaced())
        case .string(let text):
            Text(text).font(.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
        case .number(let number):
            Text(number).font(.caption.monospaced())
        case .date(let date):
            Text(date.formatted(date: .abbreviated, time: .standard)).font(.caption)
        case .data(let data):
            Text("\(data.count) bytes · \(data.base64EncodedString().prefix(32))…").font(.caption.monospaced())
        case .unknown(let type):
            Text("Value of a type this build does not read (\(type))").font(.caption).foregroundStyle(.secondary)
        }
    }
}

extension EntitlementRelationship.Kind {
    /// In the order the Shared section argues them: containers first, then identity.
    static var allKinds: [EntitlementRelationship.Kind] {
        [.applicationGroup, .keychainGroup, .iCloudContainer, .teamPrefix, .identifierNamespace]
    }
}
