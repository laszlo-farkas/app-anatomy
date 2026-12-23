import SwiftUI

/// A manually checked, explicitly scoped local monitor. It never silently
/// enables background monitoring. Close/reselect revokes the live review.
struct UpdateMonitorView: View {
    let selection: UpdateMonitorSession.Selection
    @State private var session: UpdateMonitorSession
    @State private var showReview = false
    @State private var showClear = false

    init(selection: UpdateMonitorSession.Selection) {
        self.init(selection: selection, store: Self.localStore())
    }
    /// Native component QA can use an isolated store without accessing
    /// production history or pretending to accept the app's terms.
    init(selection: UpdateMonitorSession.Selection, store: UpdateMonitorHistoryStore?) {
        self.selection = selection
        _session = State(initialValue: UpdateMonitorSession(selection: selection, store: store))
    }

    nonisolated private static func localStore() -> UpdateMonitorHistoryStore? {
        guard let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return .init(directory: parent.appendingPathComponent("com.laszlo-farkas.appanatomy.update-monitor", isDirectory:true))
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text("Compare verified snapshots of this installed app on this Mac. Checks are manual; automatic monitoring is not enabled. No data is uploaded.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if session.scope == nil {
                    Label("A matching, locally verified signing identity is required.", systemImage:"exclamationmark.shield")
                        .foregroundStyle(.secondary)
                } else if !session.historyAvailable {
                    Label("Local history could not be read safely.", systemImage:"exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Monitoring", value: session.enabled ? "Manual checks enabled for this view" : "Disabled")
                    if let last = session.latestAttempt {
                        LabeledContent("Last check", value: last.attemptedAt.formatted())
                        Label(attemptLabel(last.status), systemImage: last.status == .accepted ? "checkmark.shield" : "exclamationmark.shield")
                            .foregroundStyle(last.status == .accepted ? Color.green : Color.secondary)
                    } else {
                        Text("No previous checks.").foregroundStyle(.secondary)
                    }
                    if let latest = session.snapshots.last {
                        LabeledContent("Last verified version", value: latest.version ?? "Not declared")
                        LabeledContent("Last verified build", value: latest.build ?? "Not declared")
                        LabeledContent("Distinct snapshots", value: String(session.snapshots.count))
                        if let change = session.change {
                            Divider()
                            VStack(alignment:.leading,spacing:8) {
                                if change.versionChanged || change.buildChanged {
                                    Text("Version \(change.previousVersion ?? "Unknown") → \(change.currentVersion ?? "Unknown")")
                                        .font(.headline)
                                } else {
                                    Text("Latest distinct snapshot").font(.headline)
                                }
                                if change.buildChanged {
                                    LabeledContent("Build change", value:"\(change.previousBuild ?? "Unknown") → \(change.currentBuild ?? "Unknown")")
                                }
                                LabeledContent("Root signature fingerprint",value:change.rootCodeFingerprint == .changed ? "Changed" :
                                    change.rootCodeFingerprint == .unchanged ? "Unchanged" : "Not comparable")
                                difference("Embedded components", change.components) { "\($0.path) · \($0.kind)" }
                                difference("Declared privacy usage", change.declarations) { "\($0.category) · \($0.key) · \($0.component)" }
                                difference("Bundled launchd jobs", change.launchd) { "\($0.label) · \($0.path)" }
                                nestedDifference(change.nestedCode)
                                difference("Root signed capabilities",change.rootCapabilities){"\($0.category) · \($0.key)"}
                                Text("Signed capabilities are catalogued keys for the inspected root architecture only; nested entitlement keys and values are not compared. Declared usage and signed capabilities are not granted permissions. Actual permissions and network endpoints are not monitored here.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                            }
                        } else {
                            Text("First verified snapshot; another distinct check is needed to compare changes.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if session.busy {
                    ProgressView(session.phase == .clearing ? "Clearing local history…" :
                                 session.phase == .checking ? "Checking signature and bundle locally…" : "Loading local history…")
                }
                if let message = statusMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack {
                        primaryAction.fixedSize(horizontal:true,vertical:false)
                        disableAction.fixedSize(horizontal:true,vertical:false)
                        Spacer(minLength:12)
                        clearAction.fixedSize(horizontal:true,vertical:false)
                    }
                    VStack(alignment:.leading,spacing:8) {
                        primaryAction
                        disableAction
                        clearAction
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                }
            }
            .font(.callout).padding(8)
            .frame(maxWidth:.infinity,alignment:.leading)
        } label: {
            Label("Update Monitor",systemImage:"clock.arrow.circlepath")
        }
        .onAppear { session.reload() }
        .onDisappear { session.close() }
        .confirmationDialog("Enable manual update checks for this app?", isPresented:$showReview) {
            Button("Enable & Check") { session.enableAndCheck(explicitlyApproved:true) }
        } message: {
            Text("Review the selected app's location and signing identity. Save narrow static snapshots locally. Approval expires when leaving this view or changing the selected app. No background monitoring.")
        }
        .confirmationDialog("Clear this app's update history?", isPresented:$showClear) {
            Button("Disable and Clear History",role:.destructive) { session.clear(explicitlyApproved:true) }
        } message: {
            Text("Stop checks for this review and remove only this app's local history. Other apps are unchanged.")
        }
    }

    @ViewBuilder private var primaryAction: some View {
        if session.enabled {
            Button("Check Now", systemImage:"arrow.clockwise") { session.checkNow() }
                .disabled(session.busy)
        } else {
            Button("Enable & Check", systemImage:"shield") { showReview = true }
                .disabled(!session.eligible || session.busy)
        }
    }

    private var disableAction: some View {
        Button("Disable", systemImage:"pause.circle") { session.disable() }
            .disabled(!session.enabled && session.phase != .checking)
    }

    private var clearAction: some View {
        Button("Clear History", systemImage:"trash", role:.destructive) { showClear = true }
            .disabled(!session.historyAvailable || session.latestAttempt == nil || session.phase == .clearing)
    }

    private func attemptLabel(_ status: UpdateMonitorHistory.AttemptStatus) -> String {
        switch status {
        case .accepted: "Local signature verified"
        case .invalidSignature: "Invalid signature — previous baseline kept"
        case .signingIdentityChanged: "Signing identity changed — new review required"
        case .changed: "App changed during inspection — previous baseline kept"
        case .unavailable: "Evidence unavailable — previous baseline kept"
        }
    }

    private var statusMessage: String? {
        switch session.status {
        case .none: nil
        case .reviewRequired: "Review a signed installed app first."
        case .approvalFailed: "Selected version or signing identity could not be revalidated. Reinspect the app."
        case .recorded: "Verified snapshot saved locally."
        case .unchanged: "No change in available evidence; last check updated."
        case .failedAttemptRecorded: "Check did not establish new baseline evidence."
        case .notSaved: "The check was not saved. Review scope or history limits."
        case .historyUnavailable: "Could not safely read or update local history."
        case .cleared: "This app's history cleared; checks disabled."
        case .disabled: "Manual checks disabled. Existing history is retained."
        }
    }

    @ViewBuilder private func nestedDifference(_ value:UpdateMonitorEvidence.NestedChange)->some View {
        switch value {
        case .notComparable:LabeledContent("Nested signature fingerprints",value:"Not comparable")
        case .compared(let added,let removed,let changed):
            if added.isEmpty && removed.isEmpty && changed.isEmpty {
                LabeledContent("Nested signature fingerprints",value:"Unchanged")
            } else {
                DisclosureGroup("Nested signatures: \(added.count) added, \(removed.count) removed, \(changed.count) changed") {
                    ForEach(added.sorted(),id:\.self){Label($0,systemImage:"plus.circle")}
                    ForEach(removed.sorted(),id:\.self){Label($0,systemImage:"minus.circle")}
                    ForEach(changed.sorted(),id:\.self){Label($0,systemImage:"arrow.triangle.2.circlepath")}
                }
            }
        }
        Text("Only the selected code-directory fingerprints of independently locally validated, bounded nested code candidates are compared. Not an exhaustive per-architecture or file hash.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private func difference<Row: Hashable & Sendable>(_ title: String, _ change: UpdateMonitorEvidence.Difference<Row>,
                                                                    text: (Row) -> String) -> some View {
        switch change {
        case .notComparable:
            LabeledContent(title, value:"Not comparable")
        case .compared(let added, let removed):
            if added.isEmpty && removed.isEmpty {
                LabeledContent(title, value:"Unchanged")
            } else {
                let addedText = added.map(text).sorted()
                let removedText = removed.map(text).sorted()
                DisclosureGroup("\(title): \(added.count) added, \(removed.count) removed") {
                    ForEach(Array(addedText.enumerated()),id:\.offset) { _, value in
                        Label(value,systemImage:"plus.circle").foregroundStyle(.green).textSelection(.enabled)
                    }
                    ForEach(Array(removedText.enumerated()),id:\.offset) { _, value in
                        Label(value,systemImage:"minus.circle").foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }
}
