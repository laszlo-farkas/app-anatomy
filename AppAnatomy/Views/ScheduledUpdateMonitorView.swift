import SwiftUI

private struct UpdateMonitorLifecycleKey: EnvironmentKey {
    static let defaultValue: UpdateMonitorLifecycle? = nil
}
extension EnvironmentValues {
    var updateMonitorLifecycle: UpdateMonitorLifecycle? {
        get { self[UpdateMonitorLifecycleKey.self] }
        set { self[UpdateMonitorLifecycleKey.self] = newValue }
    }
}

/// Production control for the shared app owner. The manual-only view is
/// never mounted alongside this writer; all persistent controls use the
/// same lifecycle coordinator. Selection changes cancel uncommitted consent.
struct ScheduledUpdateMonitorView: View {
    let selection: UpdateMonitorSession.Selection
    let owner: UpdateMonitorLifecycle
    @State private var display: UpdateMonitorLifecycle.Display?
    @State private var gate = UpdateMonitorSession.Gate()
    @State private var busy = false
    @State private var consent = false
    @State private var clear = false
    @State private var clearReview: UpdateMonitorLifecycle.Display?
    @State private var message: String?

    private struct ExplanationIdentity: Hashable {
        let scope: UpdateMonitorEvidence.Scope
        let previous: Date
        let current: Date
    }

    private var entry: UpdateMonitorLifecycle.Entry? { display?.entry }
    private var mayEnable: Bool {
        display?.available == true && display?.historyAvailable == true && display?.windowActive == true &&
            display?.selectionMatches == true && selection.scope != nil && entry == nil && !busy
    }
    private var mayClear: Bool {
        display?.available == true && display?.historyAvailable == true && display?.windowActive == true &&
            display?.selectionMatches == true && display?.lastCheck != nil && !busy
    }

    var body: some View {
        GroupBox {
            VStack(alignment:.leading,spacing:12) {
                Text("Opt in to verified local checks of this installed app, at most hourly while an App Anatomy inspection window is open. No background agent or uploads.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let display {
                    if !display.available {
                        Label("Could not safely read local monitoring state.",systemImage:"exclamationmark.triangle")
                    } else {
                        LabeledContent("Monitoring",value:monitoringStatus(display))
                        if !display.historyAvailable {
                            Label("Local history could not be read safely. Monitoring can still be disabled.",systemImage:"exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let attempt=display.attempt {
                            LabeledContent("Last scheduled attempt",value:attempt.date.formatted())
                            Text(attemptStatus(attempt.status)).font(.caption).foregroundStyle(.secondary)
                        }
                        if !display.selectionMatches {
                            Label("Signing identity needs review. Disable the previous enrollment before enrolling this app again.",
                                  systemImage:"exclamationmark.shield")
                                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        } else if let last=display.lastCheck {
                            LabeledContent("Last evidence check",value:last.attemptedAt.formatted())
                            Text(last.status == .accepted ? "Local signature verified" : "No new verified baseline; previous evidence retained.")
                                .foregroundStyle(last.status == .accepted ? Color.green : Color.secondary)
                        }
                        if let latest=display.snapshots.last {
                            LabeledContent("Last verified version",value:latest.version ?? "Not declared")
                            LabeledContent("Last verified build",value:latest.build ?? "Not declared")
                            LabeledContent("Distinct snapshots",value:String(display.snapshots.count))
                            if let change=display.change {
                                Divider()
                                Text("Version \(change.previousVersion ?? "Unknown") → \(change.currentVersion ?? "Unknown")")
                                    .font(.headline)
                                if change.buildChanged {
                                    LabeledContent("Build change",value:"\(change.previousBuild ?? "Unknown") → \(change.currentBuild ?? "Unknown")")
                                }
                                LabeledContent("Root signature fingerprint",value:change.rootCodeFingerprint == .changed ? "Changed" :
                                    change.rootCodeFingerprint == .unchanged ? "Unchanged" : "Not comparable")
                                difference("Embedded components",change.components){"\($0.path) · \($0.kind)"}
                                difference("Declared privacy usage",change.declarations){"\($0.category) · \($0.key) · \($0.component)"}
                                difference("Bundled launchd jobs",change.launchd){"\($0.label) · \($0.path)"}
                                nestedDifference(change.nestedCode)
                                difference("Root signed capabilities",change.rootCapabilities){"\($0.category) · \($0.key)"}
                                Text("Signed capabilities are catalogued keys for the inspected root architecture only; nested entitlement keys and values are not compared. Declared usage and signed capabilities are not granted permissions. Actual permissions and network endpoints are not monitored here.")
                                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                                if let input=UpdateMonitorExplanation.input(change) {
                                    Divider()
                                    UpdateMonitorExplanationView(input:input)
                                        .id(ExplanationIdentity(scope:latest.scope,
                                            previous:display.snapshots[display.snapshots.count-2].inspectedAt,
                                            current:latest.inspectedAt))
                                }
                            } else {Text("First verified snapshot; another distinct check is needed to compare changes.")
                                .font(.caption).foregroundStyle(.secondary)}
                        }
                    }
                } else {ProgressView("Loading local monitoring state…")}
                if busy {ProgressView("Updating local monitoring…")}
                if let message {Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)}
                ViewThatFits(in:.horizontal) {
                    HStack {enableButton.fixedSize();disableButton.fixedSize();Spacer(minLength:12);clearButton.fixedSize()}
                    VStack(alignment:.leading,spacing:8) {enableButton;disableButton;clearButton}
                }
            }.font(.callout).padding(8).frame(maxWidth:.infinity,alignment:.leading)
        } label: {Label("Update Monitor",systemImage:"clock.arrow.circlepath")}
        .task {
            let active=UpdateMonitorSession.Gate()
            gate=active;busy=false;message=nil
            while !Task.isCancelled && active.active() {
                let latest=await owner.display(selection)
                guard active.active(),!Task.isCancelled else{break}
                // Do not change the displayed generation under a pending
                // destructive confirmation; keep the exact reviewed entry.
                if !busy && !clear && !consent { display=latest }
                do {try await Task.sleep(for:.seconds(2))} catch {break}
            }
        }
        .onDisappear {gate.revoke()}
        .confirmationDialog("Monitor this installed app?",isPresented:$consent) {
            Button("Enable Monitoring") {enable()}
        } message: {
            Text("Save the selected app's exact local path and reviewed signing scope. App Anatomy will check it locally while an inspection window is open. Monitoring remains enabled when reopening the app, until you disable it. No data is sent.")
        }
        .confirmationDialog("Clear this app's local update history?",isPresented:$clear) {
            Button("Disable and Clear History",role:.destructive) {
                let reviewed=clearReview;clearReview=nil
                if let reviewed {remove(clearHistory:true,review:reviewed)}
            }
        } message: {
            Text("Stop the displayed enrollment, if enabled, and clear only this app's reviewed signing scope. Other apps are unchanged.")
        }
    }

    private var enableButton: some View {
        Button("Enable Monitoring",systemImage:"shield"){consent=true}.disabled(!mayEnable)
    }
    private var disableButton: some View {
        Button("Disable",systemImage:"pause.circle"){remove(clearHistory:false)}
            .disabled(entry==nil || busy || display?.windowActive != true)
    }
    private var clearButton: some View {
        Button("Clear History",systemImage:"trash",role:.destructive){clearReview=display;clear=true}.disabled(!mayClear)
    }

    private func enable() {
        guard mayEnable else{return}
        let current=gate
        busy=true;message=nil
        Task { @MainActor in
            let result=await owner.enroll(selection,explicitlyApproved:true,stillApproved:{current.active()})
            let updated=await owner.display(selection)
            guard current.active(),current===gate else{return}
            display=updated;busy=false
            switch result {
            case .enrolled:message="Monitoring enabled. The first check is queued."
            case .alreadyEnrolled: message="Monitoring is already enabled."
            case .conflictingPath:message="Disable the existing enrollment before reviewing a different signer."
            case .approvalFailed:message="Selected version or signing identity could not be revalidated. Reinspect the app."
            case .notApproved:message="Monitoring was not enabled."
            case .capacity:message="Local enrollment limit reached."
            case .unavailable:message="Could not safely save monitoring consent."
            }
        }
    }
    private func remove(clearHistory:Bool,review:UpdateMonitorLifecycle.Display?=nil) {
        guard !busy,let shown=review ?? display else{return}
        let current=gate,reviewed=shown.entry
        busy=true;message=nil
        Task { @MainActor in
            var removed=false
            do {
                if let reviewed {
                    removed=try await owner.disable(reviewed,selection:selection,clearHistory:clearHistory,explicitlyApproved:true)
                } else if clearHistory {
                    removed=try await owner.clearInactive(selection,explicitlyApproved:true)
                }
            } catch {}
            let updated=await owner.display(selection)
            guard current.active(),current===gate else{return}
            display=updated;busy=false
            message=removed ? (clearHistory ? "Monitoring disabled and this history cleared." : "Monitoring disabled; history retained.") :
                "Could not complete the requested change. Review the current state."
        }
    }

    private func monitoringStatus(_ display:UpdateMonitorLifecycle.Display)->String {
        guard display.entry != nil else{return "Disabled"}
        if !display.selectionMatches || display.attempt?.status == .reviewRequired{return "Review required"}
        return display.windowActive ? "Enabled" : "Paused"
    }
    private func attemptStatus(_ status:UpdateMonitorEnrollment.ScheduleStatus)->String {
        switch status {
        case .claimed:"Attempt reserved or interrupted"
        case .completed:"Verified snapshot checked"
        case .unavailable:"Evidence unavailable — prior baseline retained"
        case .reviewRequired:"Signature or signing identity needs review"
        case .notSaved:"Could not safely save this check"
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
    @ViewBuilder private func difference<Row:Hashable & Sendable>(_ title:String,_ change:UpdateMonitorEvidence.Difference<Row>,text:(Row)->String)->some View {
        switch change {
        case .notComparable:LabeledContent(title,value:"Not comparable")
        case .compared(let added,let removed):
            if added.isEmpty && removed.isEmpty {LabeledContent(title,value:"Unchanged")}
            else {
                let a=added.map(text).sorted(),r=removed.map(text).sorted()
                DisclosureGroup("\(title): \(a.count) added, \(r.count) removed") {
                    ForEach(Array(a.enumerated()),id:\.offset){_,value in Label(value,systemImage:"plus.circle").foregroundStyle(.green).textSelection(.enabled)}
                    ForEach(Array(r.enumerated()),id:\.offset){_,value in Label(value,systemImage:"minus.circle").foregroundStyle(.secondary).textSelection(.enabled)}
                }
            }
        }
    }
}
