import SwiftUI

struct PackageInspectionView: View {
    let url: URL
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var presentation = PackageInspectionPresentation()
    @State private var report: PackageInspection?
    @State private var error: String?
    @State private var confirmLookup = false
    @State private var lookupReview: PackageInspectionPresentation.Review?
    @State private var search = ""
    @State private var containedApps: [ArchiveZIPPayload.DownloadedApp] = []
    @State private var installerInventory: InstallerPackageInventory?
    @State private var confirmInstallerTrust = false
    @State private var installerReview: PackageInspectionPresentation.Review?
    @State private var installerTrust: PackageInspection.Capture?
    @State private var installerTrustError: String?
    @State private var trustTask: Task<Void, Never>?
    @State private var deepError: String?
    @State private var analyzingApps = false
    @State private var cancellingApps = false
    @State private var showDeepGraph = false
    @State private var deepTask: Task<Void, Never>?
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Pre-install Inspection", systemImage: "shippingbox")
                    .font(.title2.bold())
                Spacer()
                if !embedded { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }
            Text(url.lastPathComponent).font(.headline).textSelection(.enabled)
            if showDeepGraph {
                DownloadedRelationshipsPane(apps: containedApps, embedded: embedded) { showDeepGraph = false }
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        GroupBox("Download") {
                            VStack(alignment: .leading, spacing: 8) {
                                LabeledContent("Format", value: report.kind.rawValue)
                                LabeledContent("Size", value: FileSize.string(report.size))
                                if let modified = report.modified {
                                    LabeledContent("Modified", value: modified.formatted())
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        BundleProvenanceCard(observation: report.provenance)
                        GroupBox("File fingerprint") {
                            VStack(alignment: .leading, spacing: 8) {
                                if let hash = report.sha256 {
                                    Text(hash).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                                    Button("Look up hash on VirusTotal…", systemImage: "arrow.up.right.square") {
                                        lookupReview = presentation.prepare(.virusTotal, report: report)
                                        confirmLookup = lookupReview != nil
                                    }.disabled(report.virusTotalURL == nil)
                                    Text("Only the SHA-256 hash is shared when you choose to open the external report. The file is never uploaded.")
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text(report.hashError ?? "Hash unavailable.").foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if report.sha256 != nil {
                            GroupBox("Contained applications") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(deepDescription(report.kind))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if analyzingApps {
                                        HStack {
                                            ProgressView(cancellingApps ? "Cancelling and cleaning up…" : "Building relationships…")
                                            Spacer()
                                            Button("Cancel") {
                                                cancellingApps = true
                                                deepTask?.cancel()
                                            }.disabled(cancellingApps)
                                        }
                                    }
                                    else if !containedApps.isEmpty {
                                        Button("Show Relationships", systemImage: "point.3.connected.trianglepath.dotted") { showDeepGraph = true }
                                    } else {
                                        Button(report.kind == .pkg ? "Inspect Installer and Contained Apps" : "Inspect Contained Apps", systemImage: "magnifyingglass") { startDeepInspection(report) }
                                            .disabled(report.sha256 == nil)
                                    }
                                    if let deepError { Text(deepError).font(.caption).foregroundStyle(.secondary) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if report.kind == .pkg {
                            GroupBox("Original Installer Signature") {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("This check is separate from the signature of contained applications. macOS may consult Apple trust services. The installer is not uploaded, run or installed.")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if trustTask != nil {
                                        ProgressView("Checking original package with macOS…")
                                    } else {
                                        Button(installerTrust == nil ? "Check Installer Signature…" : "Recheck Installer Signature…", systemImage: "signature") {
                                            installerReview = presentation.prepare(.installerTrust, report: report)
                                            confirmInstallerTrust = installerReview != nil
                                        }.disabled(report.sha256 == nil)
                                    }
                                    if let installerTrust {
                                        Text(installerTrust.text.isEmpty ? "No signature output available." : installerTrust.text)
                                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                                        if let error = installerTrust.error {
                                            Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                                        }
                                    }
                                    if let installerTrustError { Text(installerTrustError).font(.caption).foregroundStyle(.orange) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        if let installerInventory {
                            InstallerPackageInventoryView(inventory: installerInventory)
                        }
                        GroupBox(report.kind.detailsTitle) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(installerInventory == nil ? report.kind.coverage : "Original XAR entries only; the separate expanded installer inventory appears above. Nothing has been executed.").foregroundStyle(.secondary)
                                if let detailsError = report.detailsError {
                                    Label(detailsError, systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(.orange)
                                }
                                TextField("Filter output", text: $search)
                                    .textFieldStyle(.roundedBorder)
                                    .disabled(report.details.isEmpty)
                                Text(filteredDetails(report.details))
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("This is an inventory of the container, not a malware scan or a recommendation to install it.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let error {
                ContentUnavailableView("Could Not Inspect File", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else {
                Spacer()
                ProgressView("Reading file without installing…").frame(maxWidth: .infinity)
                Spacer()
            }
        }
        .padding(24)
        .frame(width: embedded ? nil : (showDeepGraph ? 1050 : 720), height: embedded ? nil : (showDeepGraph ? 720 : 650))
        .onDisappear {
            presentation.invalidate()
            deepTask?.cancel(); trustTask?.cancel()
            confirmLookup = false; confirmInstallerTrust = false
            lookupReview = nil; installerReview = nil
        }
        .task(id: url) {
            let input = url
            let request = presentation.begin(input)
            // Reloads of the same selected URL are new reviewed evidence.
            // Old nested results and pending external reviews are not reused.
            deepTask?.cancel(); trustTask?.cancel()
            report = nil; error = nil; containedApps = []; installerInventory = nil
            installerTrust = nil; installerTrustError = nil; deepError = nil
            showDeepGraph = false; search = ""
            confirmLookup = false; confirmInstallerTrust = false
            lookupReview = nil; installerReview = nil
            let worker = Task.detached(priority: .userInitiated) { try PackageInspection.inspect(input) }
            do {
                let value = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard !Task.isCancelled, presentation.publish(value, for: request) else { return }
                report = value
            } catch is CancellationError {} catch {
                guard !Task.isCancelled, presentation.isCurrent(request) else { return }
                self.error = error.localizedDescription
            }
        }
        .confirmationDialog("Check the original installer signature using macOS?",
                            isPresented: $confirmInstallerTrust, presenting: installerReview) { reviewed in
            Button("Check Signature") {
                if let report, presentation.consume(reviewed, action: .installerTrust, report: report) {
                    startInstallerTrustCheck(report)
                }
            }
        } message: { reviewed in
            Text("Apple's trust services may be contacted for this reviewed SHA-256: \(reviewed.digest). The installer is not uploaded, executed or installed.")
        }
        .confirmationDialog("Share the SHA-256 hash with VirusTotal?", isPresented: $confirmLookup,
                            presenting: lookupReview) { reviewed in
            Button("Open VirusTotal") {
                if let report, presentation.consume(reviewed, action: .virusTotal, report: report),
                   let link = report.virusTotalURL { openURL(link) }
            }
        } message: { reviewed in
            Text("This opens your browser and sends only the reviewed SHA-256: \(reviewed.digest), not the file itself.")
        }
    }

    private func startInstallerTrustCheck(_ report: PackageInspection) {
        guard let request = presentation.current, presentation.matches(report, request: request),
              report.kind == .pkg, let digest = report.sha256, trustTask == nil else { return }
        installerTrust = nil
        installerTrustError = nil
        let input = url
        trustTask = Task {
            defer { trustTask = nil }
            let worker = Task.detached(priority: .userInitiated) {
                try PackageInspection.checkInstallerSignature(input, expectedSHA256: digest)
            }
            do {
                let capture = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled, presentation.isCurrent(request) { installerTrust = capture }
            } catch is CancellationError {} catch {
                if !Task.isCancelled, presentation.isCurrent(request) { installerTrustError = DownloadInspectionFailure.message(error) }
            }
        }
    }

    private struct DeepResult: Sendable {
        let apps: [ArchiveZIPPayload.DownloadedApp]
        var installer: InstallerPackageInventory? = nil
    }

    private func startDeepInspection(_ report: PackageInspection) {
        guard let request = presentation.current, presentation.matches(report, request: request),
              !analyzingApps, let digest = report.sha256 else { return }
        analyzingApps = true
        cancellingApps = false
        deepError = nil
        let input = url
        deepTask = Task {
            defer { analyzingApps = false; cancellingApps = false; deepTask = nil }
            let worker = Task.detached(priority: .userInitiated) { () throws -> DeepResult in
                switch report.kind {
                case .zip:
                    do {
                        return try await .init(apps: DownloadedZIPMetadataInspection.inspect(input, expectedSHA256: digest))
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        // Do not lose the independently validated structural graph if
                        // original Apple metadata cannot be safely restored.
                        return try await .init(apps: ArchiveZIPPayload.reviewedZIP(at: input, sha256: digest)
                            .withDownloadedApplications { apps in apps.map { $0.presentation() } })
                    }
                case .dmg:
                    return try await .init(apps: DownloadedDMGInspection.inspect(input, expectedSHA256: digest))
                case .pkg:
                    let installer = try await DownloadedPKGInspection.inspectInstaller(input, expectedSHA256: digest)
                    return .init(apps: installer.apps, installer: installer.inventory)
                }
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard presentation.isCurrent(request) else { return }
                guard !Task.isCancelled else {
                    deepError = "Inspection cancelled. No contained app report was generated."
                    return
                }
                containedApps = result.apps
                installerInventory = result.installer
                if result.apps.isEmpty { deepError = "No application bundle was found in the reviewed container." }
                else { showDeepGraph = true }
            } catch is CancellationError {
                if presentation.isCurrent(request) {
                    deepError = "Inspection cancelled. No contained app report was generated."
                }
            } catch {
                // Never publish the retired selection's result into the new one.
                if presentation.isCurrent(request) {
                    deepError = DownloadInspectionFailure.message(error)
                }
            }
        }
    }

    private func deepDescription(_ kind: PackageInspection.Kind) -> String {
        switch kind {
        case .zip: "Inspect a verified ZIP32 snapshot up to 256 MiB. When restored files match the archive and local signing verifies, show extracted signing evidence; runtime remains unavailable."
        case .dmg: "Inspect a private, read-only disk image and detach it after analysis. Local signing evidence is checked when available; runtime and online trust are not assessed."
        case .pkg: "Expand the package in private storage without installation or running package scripts. Inspect script names, declared BOM paths and other payload files. Local app signing evidence describes the verified extracted bundle, not the installer or installation result."
        }
    }

    private func filteredDetails(_ details: String) -> String {
        if details.isEmpty { return "No output available." }
        guard !search.isEmpty else { return details }
        let lines = details.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { $0.localizedCaseInsensitiveContains(search) }
        return lines.isEmpty ? "No matching entries." : lines.joined(separator: "\n")
    }
}

private struct InstallerPackageInventoryView: View {
    let inventory: InstallerPackageInventory
    @State private var filter = ""
    var body: some View {
        GroupBox("Installer Contents") {
            VStack(alignment: .leading, spacing: 10) {
                let scripts = inventory.entries.filter { $0.kind == .script }
                let payload = inventory.entries.filter { $0.kind == .payload }
                LabeledContent("Files in Scripts directory", value: String(scripts.count))
                LabeledContent("Payload files outside app bundles", value: String(payload.count))
                LabeledContent("Bills of materials", value: String(inventory.billsOfMaterials.count))
                Text("Regular file names, declared paths and bounded UTF-8 previews. Files in Scripts may be scripts or supporting resources. Nothing has been executed.")
                    .font(.caption).foregroundStyle(.secondary)
                if inventory.partial {
                    Label("Inventory is partial; inspection limits were reached or some paths could not be read.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.caption)
                }
                TextField("Filter installer paths", text: $filter).textFieldStyle(.roundedBorder)
                let matching = inventory.entries.filter { filter.isEmpty || $0.path.localizedCaseInsensitiveContains(filter) }
                ForEach(matching.prefix(100)) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Text("\(item.kind.rawValue) · \(FileSize.string(item.size))")
                            .font(.caption2).foregroundStyle(.secondary)
                        if let preview = inventory.previews.first(where: { $0.path == item.path }) {
                            DisclosureGroup("Read text preview") {
                                Text(preview.text).font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }.font(.caption)
                        }
                    }
                }
                if matching.count > 100 {
                    Text("Showing 100 of \(matching.count) matching entries. Filter to narrow the results.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(inventory.billsOfMaterials) { bom in
                    DisclosureGroup {
                        let paths = bom.paths.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
                        Text(paths.prefix(250).joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        if paths.count > 250 {
                            Text("Showing 250 of \(paths.count) matching declared paths. Filter to narrow the results.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !bom.complete { Text("BOM listing unavailable or partial.").font(.caption).foregroundStyle(.orange) }
                    } label: { Text("\(bom.path) · \(bom.paths.count) declared paths") }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Reuses the existing native graph and evidence inspectors. The projection
/// is a detached, read-only snapshot; no staged path can open in Finder or
/// start the installed-app inspection session.
private struct DownloadedRelationshipsPane: View {
    let apps: [ArchiveZIPPayload.DownloadedApp]
    var embedded = false
    let back: () -> Void
    @State private var index = 0
    @State private var selectedEntity: AnatomyEntity.ID?
    @State private var selectedRelationship: AnatomyRelationship.ID?
    @State private var filter = AnatomyFilter.default
    @State private var section: InspectionSection = .anatomy
    @State private var selectedNodeID: String?

    var body: some View {
        if apps.indices.contains(index) {
            let app = apps[index]
            let anatomy = app.anatomy
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Download", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                    Spacer()
                    Picker("Application", selection: $index) {
                        ForEach(apps.indices, id: \.self) { i in Text(apps[i].memberPath).tag(i) }
                    }.frame(maxWidth: 360)
                    TextField("Search the anatomy", text: $filter.search)
                        .textFieldStyle(.roundedBorder).frame(width: 180)
                }
                if embedded {
                    Picker("Section", selection: $section) {
                        ForEach([InspectionSection.summary, .anatomy, .security, .entitlements, .privacy, .contents, .components, .overview], id: \.self) {
                            Label($0.rawValue, systemImage: $0.symbol).tag($0)
                        }
                    }.pickerStyle(.menu)
                } else {
                Picker("Section", selection: $section) {
                    ForEach([InspectionSection.summary, .anatomy, .security, .entitlements, .privacy, .contents, .components, .overview], id: \.self) {
                        Label($0.rawValue, systemImage: $0.symbol).tag($0)
                    }
                }.pickerStyle(.segmented)
                }
                if section == .summary {
                    OverviewView(application: nil, report: app.report, inspectedSignature: nil,
                        bundleSession: BundleSession(), privacySession: PrivacySession(), entitlementsSession: EntitlementsSession(),
                        show: { requested in
                            if [.summary, .anatomy, .security, .entitlements, .privacy, .contents, .components, .overview].contains(requested) { section = requested }
                        }, downloadedOverview: app.overview)
                } else if section == .overview {
                    if let report = app.report, let bundle = app.bundle {
                        BundleView(application: nil, report: report, signature: nil, session: BundleSession(),
                            show: { requested in
                                if [.summary, .anatomy, .security, .entitlements, .privacy, .contents, .components, .overview].contains(requested) { section = requested }
                            }, downloaded: true, downloadedAnatomy: bundle, downloadedPropertyList: app.propertyList, downloadedSignature: app.signature)
                    } else { ContentUnavailableView("Bundle Details Unavailable", systemImage: "doc.questionmark") }
                } else if section == .security {
                    CodeSignatureView(url: URL(string: "app-anatomy-archive:signature")!,
                        name: anatomy.application.name, downloaded: true, downloadedSignature: app.signature,
                        downloadedFailure: app.signatureFailure)
                } else if section == .entitlements {
                    EntitlementsView(application: nil, signature: nil, session: EntitlementsSession(),
                        showCodeSignature: { section = .security }, downloaded: true, downloadedInspection: app.entitlements)
                } else if section == .privacy {
                    PrivacyView(application: nil, signature: nil, session: PrivacySession(),
                        show: { requested in
                            if [.anatomy, .security, .entitlements, .privacy, .contents, .components].contains(requested) {
                                section = requested
                            }
                        }, downloaded: true, downloadedInspection: app.privacy, downloadedSignature: app.signature)
                } else if section == .contents || section == .components {
                    if let report = app.report {
                        AnatomyView(report: report, componentsOnly: section == .components,
                            selectedNodeID: $selectedNodeID, downloaded: true)
                    } else {
                        ContentUnavailableView("Contents Unavailable", systemImage: "folder")
                    }
                } else {
                HStack {
                    Label("Relationships", systemImage: "point.3.connected.trianglepath.dotted")
                        .font(.headline)
                    Text("\(anatomy.entities.count) entities · \(anatomy.relationships.count) relationships")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Toggle("System dependencies", isOn: $filter.includeSystemDependencies)
                        .toggleStyle(.switch).controlSize(.small)
                    if filter.focus != nil {
                        Button("Clear Focus") { filter.focus = nil }
                    }
                }
                Text(coverage(anatomy))
                    .font(.caption).foregroundStyle(.secondary)
                GeometryReader { viewport in
                HSplitView {
                    RelationshipGraphView(anatomy: anatomy.filtered(by: filter),
                        selectedEntity: $selectedEntity, selectedRelationship: $selectedRelationship,
                        focus: { filter.focus = $0 })
                        .frame(minWidth: embedded ? 300 : 480)
                    Group {
                        if let edge = anatomy.relationships.first(where: { $0.id == selectedRelationship }) {
                            AnatomyRelationshipInspector(anatomy: anatomy, relationship: edge, select: select)
                        } else if let entity = anatomy.entity(selectedEntity) ?? anatomy.root {
                            AnatomyEntityInspector(anatomy: anatomy, entity: entity,
                                select: select, selectRelationship: { selectedRelationship = $0 },
                                focus: { filter.focus = $0 }, reveal: { _ in }, allowsReveal: false)
                        }
                    }.frame(minWidth: 270, idealWidth: 300)
                }
                .frame(width: viewport.size.width, height: viewport.size.height)
                .clipped()
                }
                }
                Text(anatomy.contributions.map { "\($0.analyzer.rawValue): \($0.state.rawValue)" }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .onChange(of: index) { _, _ in
                selectedEntity = nil
                selectedRelationship = nil
                filter = .default
                selectedNodeID = nil
            }
        }
    }

    private func coverage(_ anatomy: ApplicationAnatomy) -> String {
        if let signature = anatomy.contributions.first(where: { $0.analyzer == .codeSignature }),
           signature.state == .complete || signature.state == .partial {
            return "Downloaded app · Static inspection and local signing evidence. Runtime, online trust and installed-app data are unavailable."
        }
        return "Downloaded app · Static structure only. Runtime, original signing metadata and installed-app data haven't been inspected."
    }

    private func select(_ id: AnatomyEntity.ID) {
        selectedEntity = id
        selectedRelationship = nil
    }
}
