import AppKit
import SwiftUI

/// The signature of one application or component, shown as an argument rather than a verdict.
///
/// The order of the sections is the order of the reasoning. Overview answers what a person
/// arrives with — is this signed, by whom, does it still verify — in plain words, with the
/// evidence for each line one glance away. Identity, Requirements and Nested Code each take one
/// of those further. Advanced is last and holds the cryptographic material, because this is not
/// a debugging tool for code directories and it should not look like one on opening.
///
/// Nothing here says Safe or Unsafe. A signature establishes who sealed the code and whether the
/// seal is intact; it says nothing about what the program does, and the wording never pretends
/// otherwise.
struct CodeSignatureView: View {
    @Environment(ApplicationStore.self) private var store
    let url: URL
    let name: String
    /// Set when the view is presented as a sheet over a component rather than as the
    /// application's own Security section.
    var dismiss: (() -> Void)?
    /// Takes the reader to the Entitlements section, where the full list lives.
    var showEntitlements: (() -> Void)?
    /// A snapshot uses the same native presentation but must never read
    /// temporary paths, record history, compare, or contact the network.
    var downloaded: Bool = false
    var downloadedSignature: CodeSignatureAnatomy? = nil
    var downloadedFailure: String? = nil
    private var displayedAnatomy: CodeSignatureAnatomy? {
        downloaded ? downloadedSignature : session.anatomy
    }

    enum Section: String, CaseIterable {
        case overview = "Overview", identity = "Identity", requirements = "Requirements"
        case nested = "Nested Code", history = "History", advanced = "Advanced"
    }

    @State private var session = SignatureSession()
    @State private var section: Section = .overview
    @State private var revision = 0
    @State private var comparison: SignatureComparison?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            Picker("Section", selection: $section) {
                ForEach(downloaded ? Section.allCases.filter { $0 != .history } : Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            content
            Divider()
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Asked for from the toolbar, run here, because choosing the other build and reading its
        // signature is this pane's job. Honoured on appear as well as on change, since the
        // toolbar switches to this section and asks at the same moment. Only when this is the
        // application's own section: a signature sheet over a component is not the
        // application-level comparison.
        .onAppear { honourPendingComparison() }
        .onChange(of: store.pendingComparison) { _, _ in honourPendingComparison() }
        .sheet(isPresented: Binding(get: { comparison != nil }, set: { if !$0 { comparison = nil } })) {
            if let comparison {
                SignatureComparisonView(comparison: comparison) { self.comparison = nil }
            }
        }
        .task(id: "\(url.path):\(revision)") { if !downloaded { await session.inspect(url, refresh: revision > 0) } }
    }

    @ViewBuilder
    private var content: some View {
        if let anatomy = displayedAnatomy {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch section {
                    case .overview: overview(anatomy)
                    case .identity: identity(anatomy)
                    case .requirements: requirements(anatomy)
                    case .nested: nested(anatomy)
                    case .history: if !downloaded { history(anatomy) }
                    case .advanced: advanced(anatomy)
                    }
                }
                .labeledContentStyle(InspectionFieldStyle(labelWidth: 170))
                .textSelection(.enabled)
                .padding(20)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if session.isAnalysing {
            ProgressView("Checking the code signature…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Signature Unavailable", systemImage: "seal",
                                   description: Text(downloaded ? (downloadedFailure ?? "Original signing metadata could not be verified in this download.") : (session.failure ?? "Check again to retry.")))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: displayedAnatomy?.statusSymbol ?? "seal")
                .font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                if let anatomy = displayedAnatomy {
                    Text("\(anatomy.statusLabel) · \(anatomy.signatureType.rawValue)")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(downloaded ? "Downloaded app" : url.path).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if !downloaded {
                if displayedAnatomy != nil { exportMenu }
                Button("Check Again", systemImage: "arrow.clockwise") { revision += 1 }
                    .buttonStyle(.glass).disabled(session.isAnalysing)
            }
            if let dismiss {
                Button("Done") { dismiss() }.buttonStyle(.glassProminent)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    /// The report as text, and the comparison that needs a second build to exist.
    @ViewBuilder
    private var exportMenu: some View {
        if let anatomy = displayedAnatomy {
            Menu {
                Button("Copy Summary") { copy(CodeSignatureExport.summary(anatomy)) }
                Button("Copy as Markdown") { copy(CodeSignatureExport.markdown(anatomy)) }
                Button("Copy as JSON") {
                    do { copy(try CodeSignatureExport.json(anatomy)) }
                    catch { notice = "The report could not be encoded: \(error.localizedDescription)" }
                }
                Divider()
                Button("Export JSON…") {
                    save(suggested: "\(anatomy.name)-signature.json") { try CodeSignatureExport.json(anatomy) }
                }
                Button("Export Markdown…") {
                    save(suggested: "\(anatomy.name)-signature.md") { CodeSignatureExport.markdown(anatomy) }
                }
                Divider()
                Button("Compare With Another Build…") { compare() }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let anatomy = displayedAnatomy {
                Text("\(session.isCached ? "Snapshot from" : "Checked") \(anatomy.inspectedAt.formatted(date: .abbreviated, time: .standard))")
            }
            if session.isCheckingNestedCode {
                ProgressView().controlSize(.small)
                Text("Checking nested components…")
            }
            if let notice {
                Text(notice)
                Button("Dismiss") { self.notice = nil }.buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
            // The detail pane carries its own status bar; repeating it there would be noise.
            if downloaded { Text("Downloaded snapshot · Local check only · Read-only") }
            else if dismiss != nil { Text("Local check only · read-only") }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Overview

    @ViewBuilder
    private func overview(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Code Signature") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Status", value: anatomy.statusLabel)
                LabeledContent("Signature Type", value: anatomy.signatureType.rawValue)
                LabeledContent("Signer", value: anatomy.signer?.displayName ?? "None")
                LabeledContent("Team ID") {
                    HStack(spacing: 8) {
                        Text(anatomy.teamIdentifier ?? "None")
                        if !downloaded, let team = anatomy.teamIdentifier {
                            // Everything in this application that the same team vouches for,
                            // which is a question about the whole app and not about one seal.
                            Button("Show Relationships") {
                                store.showInAnatomy(.members(of: team, type: .team))
                            }
                            .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                LabeledContent("Signing Identifier", value: anatomy.signingIdentifier ?? "None")
                if let bundle = anatomy.bundleIdentifier {
                    LabeledContent("Bundle Identifier", value: bundle)
                }
                LabeledContent("Secure Timestamp", value: anatomy.secureTimestamp
                    .map { $0.formatted(date: .abbreviated, time: .standard) } ?? "Missing")
                LabeledContent("Hardened Runtime", value: anatomy.hardenedRuntime.rawValue)
                LabeledContent("App Sandbox", value: anatomy.sandbox.rawValue)
                LabeledContent("Notarization", value: anatomy.distribution.rawValue)
                LabeledContent("Entitlements", value: anatomy.entitlements.isEmpty
                               ? "None" : "\(anatomy.entitlements.count) present")
                Text("\(anatomy.statusExplanation) \(anatomy.signatureType.meaning)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        if anatomy.identifiersDiffer {
            Label("The signing identifier and the bundle identifier differ. That is not a fault on its own; it happens in some build setups and is worth knowing.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
        }
        trust(anatomy)
        verification(anatomy)
        entitlementSummary(anatomy)
        observations(anatomy)
        if let issue = anatomy.issue {
            Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func trust(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Trust Summary") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(anatomy.trustSummary) { statement in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: statement.symbol).frame(width: 14)
                            .foregroundStyle(statement.state == .yes ? Color.secondary : Color.orange)
                            .accessibilityHidden(true)
                        Text(statement.text)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("These are statements, not a score. A signature proves who sealed the code and that the seal is intact; it is not evidence that the program is safe.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func verification(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("What Was Checked") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(anatomy.verification.checks, id: \.name) { check in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: check.outcome.symbol).frame(width: 14)
                            .foregroundStyle(check.outcome == .failed ? Color.orange : Color.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(check.name) · \(check.outcome.rawValue)")
                            Text(check.explanation).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func entitlementSummary(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Entitlements") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Sandbox", value: anatomy.sandbox.rawValue)
                LabeledContent("Library Validation", value: anatomy.libraryValidation.rawValue)
                ForEach(summaryKeys, id: \.key) { entry in
                    LabeledContent(entry.title, value: state(anatomy, entry.key).rawValue)
                }
                LabeledContent("Total Keys", value: "\(anatomy.entitlements.count)")
                Text(anatomy.libraryValidation.explanation)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let showEntitlements {
                    Button("View Entitlements", systemImage: "list.bullet.rectangle") { showEntitlements() }
                        .buttonStyle(.glass)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        if anatomy.runtimeExceptions.contains(where: \.isRequested) {
            GroupBox("Hardened Runtime Exceptions") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(anatomy.runtimeExceptions.filter(\.isRequested)) { exception in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(exception.title).font(.callout.weight(.medium))
                            Text(exception.meaning).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(exception.key).font(.caption.monospaced()).foregroundStyle(.tertiary)
                        }
                    }
                    Text("These are declarations in the signature that relax a hardened-runtime restriction. They are ordinary in applications that need them.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var summaryKeys: [(key: String, title: String)] {
        [("com.apple.security.network.client", "Network Client"),
         ("com.apple.security.network.server", "Network Server"),
         ("com.apple.security.device.camera", "Camera"),
         ("com.apple.security.device.audio-input", "Microphone")]
    }

    private func state(_ anatomy: CodeSignatureAnatomy, _ key: String) -> EvidenceState {
        guard let entitlement = anatomy.entitlements.first(where: { $0.key == key }) else { return .no }
        return CodeSignature.booleanEvidence(entitlement.value)
    }

    @ViewBuilder
    private func observations(_ anatomy: CodeSignatureAnatomy) -> some View {
        if !anatomy.observations.isEmpty {
            GroupBox("Observations") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(anatomy.observations) { observation in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: observation.symbol).frame(width: 14)
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(observation.title)
                                Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("An observation is something worth knowing, not a fault.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: - Identity

    @ViewBuilder
    private func identity(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Signing Identity") {
            VStack(alignment: .leading, spacing: 12) {
                if let signer = anatomy.signer, signer.classification != .adHoc {
                    LabeledContent("Common Name", value: signer.commonName ?? "Not stated")
                    LabeledContent("Organization", value: signer.organization ?? "Not stated")
                    LabeledContent("Organizational Unit", value: signer.organizationalUnit ?? "Not stated")
                    LabeledContent("Team Identifier", value: signer.teamIdentifier ?? "None")
                    LabeledContent("Classification", value: signer.classification.rawValue)
                } else {
                    Text(anatomy.status == .unsigned
                         ? "No signature is present, so there is no signing identity."
                         : "Ad hoc signature. No certificate-based signing identity is present: the contents are sealed, but no developer is named and no team can be held to it.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        if !anatomy.certificates.isEmpty { certificates(anatomy) }
        if let timestamp = anatomy.secureTimestamp {
            GroupBox("Secure Timestamp") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Present", value: "Yes")
                    LabeledContent("Timestamp", value: timestamp.formatted(date: .long, time: .standard))
                    Text("A secure timestamp is countersigned by a time-stamping authority. It is what shows the code was signed while the certificate was still valid, so an expired certificate does not by itself invalidate the signature.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if anatomy.status != .unsigned {
            Label("No secure timestamp. Without one, the signature cannot be shown to predate the signing certificate's expiry.",
                  systemImage: "clock.badge.questionmark")
                .font(.caption).foregroundStyle(.secondary)
        }
        notarization(anatomy)
        gatekeeper(anatomy)
        onlineTrust(anatomy)
    }

    /// Gatekeeper is a separate question from the signature, and is asked separately.
    private func gatekeeper(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Gatekeeper") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Assessment", value: anatomy.gatekeeper.verdict.rawValue)
                if anatomy.gatekeeper.verdict != .notChecked {
                    LabeledContent("Policy", value: anatomy.gatekeeper.operation)
                    LabeledContent("Assessed", value: anatomy.gatekeeper.assessedAt.formatted(date: .abbreviated, time: .standard))
                }
                Text("\(anatomy.gatekeeper.verdict.explanation) A valid signature is not a Gatekeeper verdict: Gatekeeper weighs quarantine, notarization and local policy that the signature says nothing about.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if downloaded { Text("Not assessed for this downloaded snapshot.").font(.caption).foregroundStyle(.secondary) }
                else { HStack(spacing: 10) {
                    Button("Assess with Gatekeeper", systemImage: "shield") {
                        Task { await session.checkGatekeeper() }
                    }
                    .buttonStyle(.glass).disabled(session.isCheckingGatekeeper)
                    if session.isCheckingGatekeeper { ProgressView().controlSize(.small) }
                } }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The one check that leaves this Mac, behind a button that says so.
    private func onlineTrust(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Online Trust") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Local Signature", value: anatomy.statusLabel)
                LabeledContent("Certificate Revocation", value: anatomy.onlineTrust.verdict.rawValue)
                if anatomy.onlineTrust.verdict != .notChecked {
                    LabeledContent("Authority Answered", value: anatomy.onlineTrust.revocationChecked ? "Yes" : "No")
                    LabeledContent("Checked", value: anatomy.onlineTrust.checkedAt.formatted(date: .abbreviated, time: .standard))
                    if let detail = anatomy.onlineTrust.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("\(anatomy.onlineTrust.verdict.explanation) Everything else App Anatomy reports is read from this Mac. Whether a certificate has since been revoked is held by the authority that issued it, so this check — and only this check — contacts them.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if downloaded { Text("No online checks performed for downloaded snapshots.").font(.caption).foregroundStyle(.secondary) }
                else { HStack(spacing: 10) {
                    Button("Check Revocation Online", systemImage: "network") {
                        Task { await session.checkOnlineTrust() }
                    }
                    .buttonStyle(.glass)
                    .disabled(session.isCheckingOnlineTrust || anatomy.certificates.isEmpty)
                    if session.isCheckingOnlineTrust { ProgressView().controlSize(.small) }
                } }
                if anatomy.certificates.isEmpty {
                    Text("There is no certificate chain here to check.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - History

    /// What this Mac has seen this application signed with before.
    @ViewBuilder
    private func history(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Signing History") {
            VStack(alignment: .leading, spacing: 12) {
                if session.history.isEmpty {
                    Text("Nothing recorded yet.")
                } else {
                    ForEach(session.history) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.version.map { "Version \($0)" } ?? "Version not declared")
                                .font(.callout.weight(.medium))
                            Text("\(entry.signatureType.rawValue) · team \(entry.teamIdentifier ?? "none") · \(entry.notarization)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(entry.signer ?? "No signing identity")
                                .font(.caption).foregroundStyle(.secondary)
                            if let cdHash = entry.cdHash {
                                Text(cdHash).font(.caption.monospaced()).foregroundStyle(.tertiary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Text("First seen \(entry.firstSeen.formatted(date: .abbreviated, time: .shortened)), last seen \(entry.lastSeen.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Text("History is built only from builds inspected on this Mac. One sighting means nobody has looked at another version here — not that the application has only ever been signed one way. Nothing is fetched from anywhere.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        let notes = SigningHistory.observations(session.history)
        if !notes.isEmpty {
            GroupBox("Across Sightings") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(notes) { note in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: note.symbol).frame(width: 14)
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(note.title)
                                Text(note.evidence).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !downloaded { GroupBox("Compare") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Put this signature beside another build of the same application — an older copy, or one from a different download — and see which of the identity, the protections and the entitlements moved.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Compare With Another Build…", systemImage: "arrow.left.arrow.right") { compare() }
                    .buttonStyle(.glass)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
        }
    }

    // MARK: - Actions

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

    private func honourPendingComparison() {
        guard !downloaded, store.pendingComparison == .signatures, dismiss == nil else { return }
        store.pendingComparison = nil
        compare()
    }

    private func compare() {
        guard !downloaded else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose another build to compare with \(name)."
        guard panel.runModal() == .OK, let other = panel.url else { return }
        Task {
            do { comparison = try await session.comparison(with: other) }
            catch { notice = "\(other.lastPathComponent) could not be read: \(error.localizedDescription)" }
        }
    }

    private func certificates(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Certificate Chain") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(anatomy.certificates.enumerated()), id: \.element.id) { index, certificate in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            LabeledContent("Subject", value: certificate.subject ?? certificate.commonName)
                            LabeledContent("Issuer", value: certificate.issuer ?? "Not stated")
                            LabeledContent("Serial Number", value: certificate.serialNumber ?? "Not stated")
                            LabeledContent("Valid From", value: certificate.validFrom
                                .map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Unknown")
                            LabeledContent("Valid Until", value: certificate.validUntil
                                .map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "Unknown")
                            LabeledContent("Public Key", value: [certificate.publicKeyAlgorithm,
                                                                 certificate.keySizeBits.map { "\($0) bits" }]
                                .compactMap { $0 }.joined(separator: ", "))
                            LabeledContent("Signature Algorithm", value: certificate.signatureAlgorithm ?? "Not stated")
                            LabeledContent("SHA-256", value: certificate.fingerprintSHA256)
                        }
                        .font(.caption).padding(.top, 6)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: index == 0 ? "person.text.rectangle" : "checkmark.seal")
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(certificate.commonName)
                                Text(index == 0 ? "Leaf · \(certificate.state.rawValue)"
                                     : (index == anatomy.certificates.count - 1
                                        ? "Root · \(certificate.state.rawValue)"
                                        : "Intermediate · \(certificate.state.rawValue)"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                Text("An expired certificate does not by itself mean the signature is invalid; a secure timestamp records when signing happened. Certificate contents are displayed, not independently verified ownership claims.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func notarization(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Notarization") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Result", value: anatomy.distribution.rawValue)
                LabeledContent("Stapled Ticket", value: anatomy.stapledTicket == .yes ? "Present"
                               : (anatomy.stapledTicket == .no ? "Not present" : "Not applicable"))
                Text("\(anatomy.distribution.explanation) Signed and notarized are separate facts. A missing stapled ticket does not mean the code is not notarized: the ticket can also be looked up online, and Apple's own system code carries none at all. This is not a Gatekeeper assessment.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Requirements

    @ViewBuilder
    private func requirements(_ anatomy: CodeSignatureAnatomy) -> some View {
        if let designated = anatomy.designatedRequirement {
            requirement(designated, title: "Designated Requirement",
                        note: "The designated requirement is the test the system applies when it asks whether some other copy of this code is the same code.")
        } else {
            GroupBox("Designated Requirement") {
                Text(anatomy.status == .unsigned
                     ? "Not present. Unsigned code states no requirement."
                     : "Not present.")
                    .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        ForEach(anatomy.requirements) { item in
            requirement(item, title: item.kind.rawValue, note: nil)
        }
        if anatomy.requirements.isEmpty {
            Text("No library, host, guest or client requirement is present. That is the ordinary case for an application.")
                .font(.caption).foregroundStyle(.secondary)
        }
        GroupBox("Sealed Resources") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("State", value: anatomy.resourceSeal.state.rawValue)
                if !anatomy.resourceSeal.changedPaths.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(anatomy.resourceSeal.modified, id: \.self) { Text("Modified · \($0)") }
                        ForEach(anatomy.resourceSeal.added, id: \.self) { Text("Added · \($0)") }
                        ForEach(anatomy.resourceSeal.missing, id: \.self) { Text("Missing · \($0)") }
                    }
                    .font(.caption.monospaced())
                }
                if let detail = anatomy.resourceSeal.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("A bundle's signature covers its files through a sealed manifest as well as the executable. When the seal fails, the system names the file it disagrees about.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func requirement(_ requirement: CodeRequirement, title: String, note: String?) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 10) {
                if requirement.clauses.isEmpty {
                    Text("This requirement could not be phrased in sentences; the source is below as written.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The code must:").font(.callout)
                    ForEach(requirement.clauses) { clause in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "checkmark").frame(width: 12)
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(clause.title).font(.caption).foregroundStyle(.secondary)
                                Text(clause.detail).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                DisclosureGroup("Requirement source") {
                    Text(requirement.rawValue).font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Nested code

    @ViewBuilder
    private func nested(_ anatomy: CodeSignatureAnatomy) -> some View {
        if anatomy.nestedCode.isEmpty {
            if session.isCheckingNestedCode {
                ProgressView("Checking the components this bundle carries…")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ContentUnavailableView("No Nested Code Found", systemImage: "shippingbox",
                                       description: Text(anatomy.nestedCodeIssue
                                                         ?? "No frameworks, helpers, services or plug-ins were found inside this bundle."))
            }
        } else {
            GroupBox("Nested Code") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Components", value: "\(anatomy.nestedCode.count)")
                    LabeledContent("Verify", value: "\(anatomy.validNestedCount)")
                    LabeledContent("Do Not Verify", value: "\(anatomy.invalidNestedCount)")
                    // Neither verified nor failed: not examined. A count of its own, because
                    // folding it into either of the two above would state something untrue.
                    if anatomy.undeterminedNestedCount > 0 {
                        LabeledContent("Could Not Determine", value: "\(anatomy.undeterminedNestedCount)")
                    }
                    LabeledContent("Same Team", value: "\(anatomy.nestedCode.count { $0.relationship == .sameTeam })")
                    LabeledContent("Third Party", value: "\(anatomy.nestedCode.count { $0.relationship == .differentTeam })")
                    // Counted apart from the components above, and never among the unsigned:
                    // a folder of resources has no signature to be missing.
                    if !anatomy.nonCodeComponents.isEmpty {
                        LabeledContent("Not Code", value: "\(anatomy.nonCodeComponents.count)")
                        Text("Components that bear no executable are not asked whether they are signed. No code is not unsigned code, and counting them as unsigned would invent a finding.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("A component signed by a different team is an ordinary third-party library, signed by the people who wrote it. It is reported because it is worth knowing, not because it is a fault.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(componentGroups(anatomy), id: \.type) { group in
                GroupBox(group.type) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(group.components) { component in self.component(component) }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let issue = anatomy.nestedCodeIssue {
                Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func component(_ component: NestedCodeSignature) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: component.statusSymbol).frame(width: 16)
                .foregroundStyle(component.status == .invalid ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(component.url.lastPathComponent).font(.callout)
                Text("\(component.statusLabel) · \(component.signatureType.rawValue) · \(component.relationship.rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                Text(component.path).font(.caption.monospaced()).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.middle)
                if let signer = component.signerName {
                    Text(signer).font(.caption).foregroundStyle(.secondary)
                }
                if let issue = component.issue {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func componentGroups(_ anatomy: CodeSignatureAnatomy) -> [(type: String, components: [NestedCodeSignature])] {
        var order: [String] = []
        var grouped: [String: [NestedCodeSignature]] = [:]
        for component in anatomy.nestedCode {
            let key = component.componentType.rawValue
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(component)
        }
        return order.map { ($0, grouped[$0] ?? []) }
    }

    // MARK: - Advanced

    @ViewBuilder
    private func advanced(_ anatomy: CodeSignatureAnatomy) -> some View {
        if let directory = anatomy.primaryCodeDirectory {
            GroupBox("Code Directory") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Version", value: directory.versionText)
                    LabeledContent("Hash Type", value: directory.hashType)
                    LabeledContent("Page Size", value: directory.pageSizeText)
                    LabeledContent("Code Slots", value: "\(directory.codeSlots)")
                    LabeledContent("Special Slots", value: "\(directory.specialSlots)")
                    LabeledContent("Identifier", value: directory.identifier ?? "Not stated")
                    LabeledContent("Team Identifier", value: directory.teamIdentifier ?? "Not stated")
                    if let architecture = anatomy.codeDirectoryArchitecture {
                        LabeledContent("Architecture", value: architecture)
                    }
                    Text("Each code slot is the hash of one page of the executable. The special slots cover the Info.plist, the resource manifest, the entitlements and the requirements.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let cdHash = anatomy.cdHash {
            GroupBox("Code Directory Hash") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(cdHash).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                    Text("The CDHash identifies this exact build. It is what the kernel compares, and what an allow-list or a bug report would name.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if anatomy.codeDirectories.count > 1 {
            GroupBox("Code Directories") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(anatomy.codeDirectories) { directory in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(directory.hashType)\(directory.isPrimary ? " · primary" : "")").font(.callout)
                            Text(directory.cdHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    Text("More than one code directory means the same code is hashed more than one way, so systems that prefer different algorithms can both read the signature.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !anatomy.flags.isEmpty {
            GroupBox("Code Signing Flags") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(anatomy.flags) { flag in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(flag.title) · \(flag.constant)").font(.callout)
                            Text(flag.meaning).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let raw = anatomy.rawFlags {
                        Text(String(format: "Raw value 0x%x", raw)).font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let cms = anatomy.cms {
            GroupBox("CMS Signature") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Present", value: "Yes")
                    LabeledContent("Size", value: FileSize.string(Int64(cms.byteCount)))
                    LabeledContent("Certificates", value: "\(cms.certificateCount)")
                    LabeledContent("Digest Algorithms", value: cms.digestAlgorithms.isEmpty
                                   ? "Not stated" : cms.digestAlgorithms.joined(separator: ", "))
                    LabeledContent("Signing Time", value: cms.signingTime
                        .map { $0.formatted(date: .abbreviated, time: .standard) } ?? "Not stated")
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        evidence(anatomy)
        if let raw = anatomy.rawEntitlements {
            GroupBox("Raw Entitlements") {
                DisclosureGroup("Property list source") {
                    Text(raw).font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
                .padding(8)
            }
        }
    }

    private func evidence(_ anatomy: CodeSignatureAnatomy) -> some View {
        GroupBox("Evidence") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(anatomy.evidence) { piece in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(piece.subject).font(.callout)
                        Text(piece.detail).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("from \(piece.source.rawValue.lowercased())").font(.caption).foregroundStyle(.tertiary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Text("Every statement this section makes is listed here with where it was read.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
