import AppKit
import SwiftUI

/// The second level of Uninstall Anatomy: removal, with the evidence still attached.
///
/// The order is the argument. Stop what is running, show exactly what would go and why,
/// move it to the Trash, then look again and say what is left. At no point is a number
/// offered without the reasoning behind it, and at no point is a name resemblance ticked
/// on someone's behalf.
struct SafeUninstallSheet: View {
    @Bindable var execution: UninstallExecution
    let dismiss: () -> Void
    /// Called when the application bundle itself was removed, so the library can catch up.
    let didRemoveApplication: () -> Void

    @State private var hasAttemptedStop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView { stageContent.padding(20) }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 660, height: 620)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconView(applicationURL: execution.application.url, size: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private var title: String {
        switch execution.stage {
        case .stopping: "\(execution.application.name) is running"
        case .preview: "Remove \(execution.application.name)?"
        case .working: "Moving items to the Trash…"
        case .finished: execution.outcome?.isComplete == true
            ? "\(execution.application.name) removed"
            : "\(execution.application.name) partly removed"
        }
    }

    private var subtitle: String {
        switch execution.stage {
        case .stopping:
            "Anything still running can write its files back as they are removed. Quitting first is the difference between a clean removal and one that undoes itself."
        case .preview:
            countSentence
        case .working:
            "Nothing is deleted permanently. Every item goes to the Trash, where you can put it back."
        case .finished:
            "Everything removed is in the Trash until you empty it."
        }
    }

    /// The sentence that separates this from a cleaner: the count, its composition, and the
    /// promise that each part can be inspected.
    private var countSentence: String {
        let plan = execution.plan
        let confirmed = plan.items.count { $0.file.confidence == .confirmed }
        let likely = plan.items.count { $0.file.confidence == .likely }
        let possible = plan.items.count { $0.file.confidence == .possible }
        return "\(plan.items.count) related items were found: \(confirmed) confirmed, \(likely) likely, \(possible) by name only. The evidence for every one of them is here."
    }

    // MARK: Stages

    @ViewBuilder
    private var stageContent: some View {
        switch execution.stage {
        case .stopping: stopping
        case .preview: preview
        case .working: ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        case .finished: finished
        }
    }

    private var stopping: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let summary = execution.plan.running.summary {
                GroupBox {
                    Label(summary, systemImage: "bolt.horizontal.circle")
                        .font(.callout).labelStyle(.titleAndIcon)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                }
            }
            if let report = execution.stopReport {
                GroupBox("Result") {
                    VStack(alignment: .leading, spacing: 10) {
                        stopGroup("Stopped", report.stopped, symbol: "checkmark.circle")
                        stopGroup("Still running", report.stillRunning, symbol: "exclamationmark.circle")
                        stopGroup("Not ours to stop", report.refused, symbol: "lock")
                        if !report.refused.isEmpty {
                            Text("These run as another user, usually root. App Anatomy asks for no elevated rights, so it cannot stop them — and it will not remove the files they run from either.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if report.isClear {
                            Text("Nothing belonging to this application is running now.")
                                .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
            }
            Text("You can continue without quitting. The removal will still run, but a running component may recreate what it owns.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func stopGroup(_ title: String, _ names: [String], symbol: String) -> some View {
        if !names.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: symbol).font(.caption.weight(.medium))
                    .frame(width: 130, alignment: .leading)
                Text(names.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 18) {
            selectionSummary
            ForEach(execution.plan.populatedGroups, id: \.self) { group in
                planGroup(group)
            }
            Text("Items are moved to the Trash, never deleted outright, and the application bundle goes last so a failure leaves it installed rather than half-gone.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectionSummary: some View {
        GroupBox {
            HStack(alignment: .top, spacing: 28) {
                summaryFigure("Selected", "\(execution.plan.selected.count)")
                summaryFigure("Kept", "\(execution.plan.kept.count)")
                summaryFigure(execution.plan.selectionIsLowerBound ? "Frees · At Least" : "Frees",
                              UninstallView.size(execution.plan.selectedBytes))
                Spacer(minLength: 0)
            }
            .padding(8)
        }
    }

    private func summaryFigure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func planGroup(_ group: UninstallPlan.Eligibility) -> some View {
        let items = execution.plan.items(group)
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Label(group.rawValue, systemImage: group.symbol).font(.callout.weight(.medium))
                    Spacer()
                    if group.isActionable {
                        Button(items.allSatisfy(\.isSelected) ? "Deselect All" : "Select All") {
                            execution.selectAll(group, !items.allSatisfy(\.isSelected))
                        }
                        .buttonStyle(.link).font(.caption)
                    }
                }
                Text(group.explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(items) { item in
                    PlanRow(item: item, execution: execution)
                    if item.id != items.last?.id { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    @ViewBuilder
    private var finished: some View {
        if let outcome = execution.outcome {
            VStack(alignment: .leading, spacing: 18) {
                GroupBox {
                    HStack(alignment: .top, spacing: 28) {
                        summaryFigure("Removed", "\(outcome.removed.count)")
                        summaryFigure(outcome.recoveryIsLowerBound ? "Recovered · At Least" : "Recovered",
                                      UninstallView.size(outcome.recoveredBytes))
                        summaryFigure("Kept", "\(outcome.keptCount)")
                        if !outcome.failed.isEmpty {
                            summaryFigure("Could not remove", "\(outcome.failed.count)")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                }
                if !outcome.failed.isEmpty {
                    GroupBox("Could not be removed") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(outcome.failed) { result in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.file.name).font(.callout)
                                    Text(result.failure ?? "").font(.caption).foregroundStyle(.secondary)
                                    Text(result.file.url.path).font(.caption.monospaced())
                                        .foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                }
                if outcome.administratorCount > 0 {
                    GroupBox("Left for an administrator") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(outcome.administratorCount) \(outcome.administratorCount == 1 ? "item lives" : "items live") where only an administrator can write. App Anatomy asks for no elevated rights, so these were not touched.")
                                .font(.callout).fixedSize(horizontal: false, vertical: true)
                            ForEach(execution.plan.items(.needsAdministrator)) { item in
                                HStack(spacing: 8) {
                                    Text(item.file.url.path).font(.caption.monospaced())
                                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Button("Reveal") {
                                        NSWorkspace.shared.activateFileViewerSelecting([item.file.url])
                                    }
                                    .buttonStyle(.link).font(.caption)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    }
                }
                leftoverScan
                GroupBox {
                    Label("Everything removed is in the Trash. Nothing was deleted permanently, so a wrong judgement here is recoverable.",
                          systemImage: "trash")
                        .font(.callout).labelStyle(.titleAndIcon)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                }
            }
        }
    }

    /// The second look. It is allowed to disagree with the report above it.
    @ViewBuilder
    private var leftoverScan: some View {
        GroupBox("Post-Uninstall Scan") {
            VStack(alignment: .leading, spacing: 8) {
                if execution.isRescanning {
                    ProgressView("Looking again…").controlSize(.small)
                } else if let leftovers = execution.leftovers {
                    let confirmed = leftovers.files.filter { $0.confidence == .confirmed }
                    let rest = leftovers.files.filter { $0.confidence != .confirmed }
                    Text(confirmed.isEmpty
                         ? "No confirmed leftovers found."
                         : "\(confirmed.count) confirmed \(confirmed.count == 1 ? "item is" : "items are") still present.")
                        .font(.callout)
                    ForEach(confirmed) { file in
                        Text(file.url.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if !rest.isEmpty {
                        Text("\(rest.count) possible \(rest.count == 1 ? "leftover" : "leftovers") remain, none of them confirmed. They were never selected for removal.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("The second scan could not be run.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        HStack {
            switch execution.stage {
            case .stopping:
                Button("Cancel", action: dismiss)
                Spacer()
                Button("Continue Without Quitting") { execution.skipStopping() }
                Button(hasAttemptedStop ? "Force Quit" : "Quit \(execution.application.name)") {
                    Task {
                        await execution.stopRunningComponents(force: hasAttemptedStop)
                        hasAttemptedStop = true
                        if execution.stopReport?.isClear == true { execution.skipStopping() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(execution.isStopping)
            case .preview:
                Button("Cancel", action: dismiss)
                Spacer()
                Button("Move \(execution.plan.selected.count) \(execution.plan.selected.count == 1 ? "Item" : "Items") to Trash") {
                    let removesApplication = execution.plan.includesApplicationBundle
                    Task {
                        await execution.perform()
                        if removesApplication { didRemoveApplication() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!execution.plan.canProceed)
            case .working:
                Spacer()
                ProgressView().controlSize(.small)
            case .finished:
                Button("Open Trash") {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser
                        .appending(path: ".Trash"))
                }
                Spacer()
                Button("Done", action: dismiss).buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }
}

/// One proposed item, with its checkbox and its evidence in the same place.
private struct PlanRow: View {
    let item: UninstallPlan.Item
    /// The flow itself rather than a callback: a stored closure cannot carry main-actor
    /// isolation into the checkbox's binding without tripping strict concurrency.
    let execution: UninstallExecution
    @State private var isExplaining = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Toggle(isOn: Binding(get: { item.isSelected },
                                     set: { execution.select(item.id, $0) })) {
                    Text(item.file.name).lineLimit(1).truncationMode(.middle)
                }
                .disabled(!item.isSelectable)
                .help(item.isSelectable ? item.file.url.path
                      : "App Anatomy will not remove this. \(item.eligibility.explanation)")
                Spacer(minLength: 8)
                Label(item.file.confidence.rawValue, systemImage: item.file.confidence.symbol)
                    .font(.caption).foregroundStyle(.secondary)
                Text(item.file.bytes.map { FileSize.string($0) }
                     ?? "Size unknown")
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .trailing)
            }
            Text("\(item.file.category.rawValue) · \(item.file.url.path)")
                .font(.caption.monospaced()).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
            DisclosureGroup("Why is this related?", isExpanded: $isExplaining) {
                EvidenceList(file: item.file)
            }
            .font(.caption)
        }
        .padding(.vertical, 4)
    }
}
