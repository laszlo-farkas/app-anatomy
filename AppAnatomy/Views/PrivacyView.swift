import AppKit
import SwiftUI

/// What an application declares about private data, and — just as deliberately — what none of
/// that proves.
///
/// The layout exists to stop one particular misreading. "Camera Access" is four different claims
/// wearing one label, so every area on this screen shows four rows: what the app *declares*, what
/// its signature makes it *able* to do, what the person using this Mac has *allowed*, and what
/// has been *observed*. Three of those are usually Unknown or Not Monitored, and that is the
/// honest answer rather than a gap — a reader who leaves knowing that App Anatomy cannot see
/// their permissions has learned something true, where one who leaves believing a usage
/// description means the camera was used has learned something false.
///
/// There is no score, and no red. The vocabulary is Declared, Not Declared, Unknown, Not
/// Monitored — never Safe or Dangerous.
struct PrivacyView: View {
    @Environment(ApplicationStore.self) private var store
    let application: InstalledApplication?
    let signature: CodeSignature?
    let session: PrivacySession
    /// Follows a pointer into the pane that can answer what this one deliberately does not.
    var show: ((InspectionSection) -> Void)?
    var downloaded = false
    var downloadedInspection: PrivacyInspection? = nil
    var downloadedSignature: CodeSignatureAnatomy? = nil
    @State private var showsEvidence = false
    @State private var expanded: Set<String> = []

    var body: some View {
        Group {
            if let inspection = downloaded ? downloadedInspection : session.inspection {
                ScrollView {
                    content(inspection).padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .textSelection(.enabled)
            } else if session.isInspecting {
                ProgressView("Reading privacy declarations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Privacy Information Unavailable", systemImage: "hand.raised",
                                       description: Text(downloaded ? "Privacy declarations could not be established for this downloaded copy." : (session.failure ?? "Inspect the application again to retry.")))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: "\(application?.id.path ?? "downloaded"):\(signature == nil ? "unsigned" : "signed")") {
            if !downloaded, let application { await session.inspect(application.url, signature: signature) }
        }
    }

    @ViewBuilder
    private func content(_ inspection: PrivacyInspection) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Declaration, capability, permission and activity are four different things. This pane keeps them apart and never infers one from another.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            summary(inspection)
            network
            areas(inspection)
            manifests(inspection)
            components(inspection)
            observations(inspection)
            evidence(inspection)
            issues(inspection)
            Text("Inspected \(inspection.inspectedAt.formatted(date: .abbreviated, time: .standard)). Read-only: nothing here changes a permission, and nothing here reads the privacy database macOS keeps for other applications.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Network

    /// What the signature permits on the network, and a pointer to what was observed.
    ///
    /// Here rather than among the areas because it is not one of them. A connection is not a
    /// privacy event: an application that reaches its own server to check for an update and one
    /// that ships a contact list do exactly the same thing as far as a socket is concerned, and
    /// this pane will not pretend otherwise. What it can say is what the signature permits and
    /// where the observations live.
    @ViewBuilder
    private var network: some View {
        let capability = downloaded ? snapshotNetworkCapability : NetworkCapability.read(signature)
        GroupBox("Network") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 28) {
                    field("Outgoing Connections", downloaded && snapshotNetworkCapability == .unknown ? "Unknown" : capability.clientSummary)
                    field("Incoming Connections", downloaded && snapshotNetworkCapability == .unknown ? "Unknown" : capability.serverSummary)
                    // Not a string saying "not monitored here". The domain states that another
                    // inspector owns the question, and the interface turns that into a button.
                    if downloaded { field("Observed Activity", "Unavailable") }
                    else {
                        DeterminationField(title: "Observed Activity",
                                           determination: PrivacyNetworkActivity.observedHosts,
                                           format: { "\($0) hosts" },
                                           navigate: show.map { show in { show(InspectionSection($0)) } })
                    }
                    Spacer(minLength: 0)
                }
                Text("\(capability.explanation) A network connection is not in itself a privacy event, and nothing on this screen infers one from another.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
        }
    }

    private var snapshotNetworkCapability: NetworkCapability {
        guard let report = downloadedSignature, report.status?.verified == true else { return .unknown }
        func declared(_ key: String) -> EvidenceState {
            guard let entitlement = report.entitlements.first(where: { $0.key == key }) else { return .no }
            return CodeSignature.booleanEvidence(entitlement.value)
        }
        return NetworkCapability(sandbox: report.sandbox, client: declared(EntitlementCatalog.networkClientKey),
                                 server: declared(EntitlementCatalog.networkServerKey))
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold())
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Summary

    private func summary(_ inspection: PrivacyInspection) -> some View {
        let counts = inspection.summary
        return GroupBox("Privacy Summary") {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Declarations", value: "\(counts.declarations)")
                LabeledContent("Capabilities", value: downloaded && downloadedSignature == nil ? "Unavailable" : "\(counts.capabilities)")
                LabeledContent("Granted Permissions", value: downloaded ? "Unavailable" : "\(counts.grantedPermissions)")
                LabeledContent("Denied Permissions", value: downloaded ? "Unavailable" : "\(counts.deniedPermissions)")
                LabeledContent("Unknown Permissions", value: "\(counts.unknownPermissions)")
                LabeledContent("Observed Runtime Access", value: downloaded ? "Unavailable" : "\(counts.observedActivity)")
                LabeledContent("Components Inspected",
                               value: "\(counts.components)\(inspection.truncated ? " · partial" : "")")
                LabeledContent("Privacy Manifests", value: "\(counts.manifests)")
                Text("Counts, not a score. App Anatomy does not grade privacy, because a number would let a reader skip the evidence — which is the only part that is actually true.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout).padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Areas

    private func areas(_ inspection: PrivacyInspection) -> some View {
        GroupBox("Privacy Areas") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(inspection.categories.enumerated()), id: \.element.id) { index, summary in
                    if index > 0 { Divider() }
                    area(summary, in: inspection)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One area, as a row that opens onto its own evidence.
    ///
    /// The spoken label is set explicitly and says all four layers. A disclosure group with a
    /// custom label has no title of its own, and "disclosure triangle" nineteen times running
    /// would be useless for a feature whose whole purpose is telling somebody what an app can
    /// reach. Verified in the running application through the accessibility API — System Events
    /// reports these as empty whether or not a label is set, so it cannot answer the question.
    private func area(_ summary: PrivacyCategorySummary, in inspection: PrivacyInspection) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded.contains(summary.id) },
            set: { if $0 { expanded.insert(summary.id) } else { expanded.remove(summary.id) } }
        )) {
            detail(summary, in: inspection)
                .padding(.top, 8).padding(.leading, 2).padding(.bottom, 10)
        } label: {
            // Two columns where the detail pane is wide, stacked when it is not: the four
            // layers have to stay readable at any width, because that is the whole point.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Label(summary.category.rawValue, systemImage: summary.category.symbol)
                        .font(.callout.weight(.medium))
                        .frame(width: 190, alignment: .leading)
                    states(summary)
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Label(summary.category.rawValue, systemImage: summary.category.symbol)
                        .font(.callout.weight(.medium))
                    states(summary)
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityLabel("""
            \(summary.category.rawValue). Declaration \(summary.declarationState.summary). \
            Permission \(summary.permission.state.rawValue). \
            Activity \(summary.activity.state.rawValue).
            """)
        .accessibilityHint("Shows the declaration, capability, permission and activity evidence")
    }

    private func states(_ summary: PrivacyCategorySummary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
            state("Declaration", summary.declarationState.summary,
                  emphasised: summary.declarationState == .present)
            state("Permission", summary.permission.state.summaryLabel, emphasised: false)
            state("Activity", summary.activity.state.rawValue, emphasised: false)
        }
    }

    private func state(_ label: String, _ value: String, emphasised: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.tertiary)
            Text(value).font(.caption).foregroundStyle(emphasised ? .primary : .secondary)
        }
        .frame(width: 128, alignment: .leading)
    }

    /// §85: one area, opened. Every claim names its key, its file and what it does not mean.
    @ViewBuilder
    private func detail(_ summary: PrivacyCategorySummary, in inspection: PrivacyInspection) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(summary.category.explanation)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            layer("Declaration", value: summary.declarationState.rawValue,
                  explanation: summary.category.declarationExplanation) {
                if summary.declarations.isEmpty, !summary.variants.isEmpty {
                    variants(summary)
                }
                ForEach(summary.declarations) { declaration in
                    VStack(alignment: .leading, spacing: 4) {
                        if !declaration.usageDescription.isEmpty {
                            Text("“\(declaration.usageDescription)”")
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("Declared with an empty usage description.")
                                .foregroundStyle(.secondary)
                        }
                        Text(declaration.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text("\(declaration.evidence.location ?? "Info.plist") · \(inspection.componentName(declaration.component))")
                            .font(.caption).foregroundStyle(.tertiary)
                        if declaration.deprecated {
                            Text("A legacy key\(declaration.replacementKey.map { ", superseded by \($0)" } ?? ""). macOS still reads it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if declaration.availability == .otherPlatform {
                            Text("This key belongs to another Apple platform; macOS does not use it.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !declaration.isKnown {
                            Text("Not in this build's catalog. Shown with its own name and value rather than dropped.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if !summary.declarations.isEmpty, !summary.variants.isEmpty { variants(summary) }
            }

            layer("Capability", value: summary.capabilityState.rawValue,
                  explanation: "An entitlement is a signed capability. It says what the code is able to reach, never that it reached it, and never that anybody allowed it to.") {
                ForEach(summary.capabilities) { capability in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(capability.displayName)
                        Text(capability.key).font(.caption.monospaced()).foregroundStyle(.secondary)
                        // Named, because an application and its four helpers each carrying the
                        // same entitlement otherwise reads as five identical mystery entries.
                        Text(inspection.componentName(capability.component))
                            .font(.caption).foregroundStyle(.tertiary)
                        Text(capability.meaning).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !capability.values.isEmpty {
                            Text(capability.values.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            ForEach(summary.facts) { fact in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(fact.label, value: "\(fact.values.count)")
                    ForEach(fact.values, id: \.self) { value in
                        Text(value).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }

            layer("Permission", value: summary.permission.state.rawValue,
                  explanation: summary.permission.state.explanation) {
                LabeledContent("Source", value: summary.permission.source.rawValue)
                LabeledContent("Certainty", value: summary.permission.certainty.rawValue)
                ForEach(summary.permission.evidence) { piece in
                    Text(piece.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            layer("Activity", value: summary.activity.state.rawValue,
                  explanation: summary.activity.state.explanation) {
                LabeledContent("Source", value: summary.activity.source.rawValue)
            }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func variants(_ summary: PrivacyCategorySummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(summary.variants) { variant in
                LabeledContent(variant.name) {
                    Text(variant.state + (variant.deprecated ? " · legacy key" : ""))
                        .foregroundStyle(variant.declared ? .primary : .secondary)
                }
            }
        }
        .font(.caption)
    }

    /// One of the four layers: a state, what the state means, and the facts underneath it.
    @ViewBuilder
    private func layer<Content: View>(_ name: String, value: String, explanation: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(name, value: value)
            Text(explanation).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Manifests

    @ViewBuilder
    private func manifests(_ inspection: PrivacyInspection) -> some View {
        GroupBox("Privacy Manifest") {
            VStack(alignment: .leading, spacing: 12) {
                if inspection.manifests.isEmpty {
                    Text("No PrivacyInfo.xcprivacy file was found in the application or in anything it ships. macOS does not require one for a Mac app, so this is a fact rather than a fault.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    let aggregate = inspection.aggregate
                    LabeledContent("Tracking", value: aggregate.declaresTracking
                                   ? "Declared by \(aggregate.trackingDeclaredBy.joined(separator: ", "))"
                                   : "Not declared")
                    LabeledContent("Tracking Domains", value: "\(aggregate.trackingDomainCount)")
                    LabeledContent("Collected Data Types", value: "\(aggregate.collectedDataTypeCount)")
                    LabeledContent("Required Reason APIs", value: "\(aggregate.requiredReasonAPICount)")
                    LabeledContent("Manifests", value: "\(aggregate.manifestCount)")
                    Text("A manifest is what a developer wrote down. Tracking declared is a declaration of tracking, not an observation of it — and tracking not declared is a declaration too.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    ForEach(inspection.manifests) { manifest in
                        DisclosureGroup {
                            manifestDetail(manifest)
                        } label: {
                            HStack {
                                Label(manifest.component == "." ? "Main App" : manifest.component,
                                      systemImage: manifest.componentKind.symbol)
                                Spacer(minLength: 8)
                                Text(manifest.tracking == true ? "Declares tracking" : "No tracking declared")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                    }
                    if !aggregate.componentsWithoutManifest.isEmpty {
                        Text("No manifest in: \(aggregate.componentsWithoutManifest.joined(separator: ", "))")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout).padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func manifestDetail(_ manifest: PrivacyManifest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(manifest.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                // Which component ships this file matters: a tracking declaration made by an
                // embedded SDK reads identically here and means something rather different.
                if !downloaded, let application {
                    Button("Show in Anatomy", systemImage: "point.3.connected.trianglepath.dotted") {
                        store.showInAnatomy(.file(at: application.url.appendingPathComponent(manifest.path).path))
                    }
                    .buttonStyle(.link).font(.caption).labelStyle(.titleAndIcon)
                }
            }
            LabeledContent("Tracking", value: manifest.tracking.map { $0 ? "Declared" : "Not declared" }
                           ?? "Not stated in this manifest")
            if !manifest.trackingDomains.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("Tracking Domains", value: "\(manifest.trackingDomains.count)")
                    ForEach(manifest.trackingDomains, id: \.self) { domain in
                        Text(domain).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
            ForEach(manifest.collectedDataTypes) { type in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(type.displayName) · \(type.group)").font(.callout.weight(.medium))
                    LabeledContent("Linked to User", value: type.linkedToUser ? "Yes" : "No")
                    LabeledContent("Used for Tracking", value: type.usedForTracking ? "Yes" : "No")
                    if !type.purposes.isEmpty {
                        LabeledContent("Purposes", value: type.purposes.joined(separator: ", "))
                    }
                    if !type.isKnown {
                        Text("\(type.identifier) is not in this build's catalog.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
            }
            ForEach(manifest.requiredReasonAPIs) { api in
                VStack(alignment: .leading, spacing: 2) {
                    Text(api.displayName).font(.callout.weight(.medium))
                    ForEach(api.reasons) { reason in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(reason.code).font(.caption.monospaced())
                            Text(reason.explanation ?? "No description for this code in this build's catalog.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !manifest.unknownKeys.isEmpty {
                Text("Keys kept as written: \(manifest.unknownKeys.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue = manifest.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.top, 8).padding(.leading, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Components

    @ViewBuilder
    private func components(_ inspection: PrivacyInspection) -> some View {
        let declaring = inspection.components.filter { component in
            inspection.declarations.contains { $0.component == component.path }
                || inspection.manifests.contains { $0.component == component.path }
        }
        if declaring.count > 1 {
            GroupBox("Declared By") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Privacy metadata found inside an embedded component belongs to that component. An analytics SDK declaring tracking is that SDK's declaration, and does not by itself mean the application tracks anybody.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(declaring) { component in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(component.name, systemImage: component.kind.symbol)
                                .font(.callout.weight(.medium))
                            let areas = inspection.declarations
                                .filter { $0.component == component.path }
                                .map { $0.category.rawValue }
                            Text(uniqueList(areas).isEmpty ? "Privacy manifest only" : uniqueList(areas).joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(component.path == "." ? component.kind.rawValue : component.path)
                                .font(.caption).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func uniqueList(_ values: [String]) -> [String] {
        var result: [String] = []
        for value in values where !result.contains(value) { result.append(value) }
        return result
    }

    // MARK: - Observations, evidence, issues

    @ViewBuilder
    private func observations(_ inspection: PrivacyInspection) -> some View {
        if !inspection.observations.isEmpty {
            GroupBox("Observations") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(inspection.observations) { observation in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: observation.symbol)
                                .foregroundStyle(.secondary).frame(width: 14)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(observation.title)
                                Text(observation.evidence).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    Text("Statements with their evidence attached, in no order of severity. None of these is a verdict about the application.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func evidence(_ inspection: PrivacyInspection) -> some View {
        if !inspection.evidence.isEmpty {
            DisclosureGroup("Evidence (\(inspection.evidence.count))", isExpanded: $showsEvidence) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(inspection.evidence) { piece in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(piece.detail).fixedSize(horizontal: false, vertical: true)
                            Text([piece.kind.rawValue, piece.source.rawValue, piece.location, piece.key]
                                .compactMap { $0 }.joined(separator: " · "))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .font(.caption)
                .padding(.top, 8).padding(.leading, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func issues(_ inspection: PrivacyInspection) -> some View {
        if !inspection.issues.isEmpty {
            GroupBox("What Could Not Be Read") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(inspection.issues, id: \.self) { issue in
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.caption).padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
