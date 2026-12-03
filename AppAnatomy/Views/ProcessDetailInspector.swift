import AppKit
import SwiftUI

/// Everything known about one running process, and why it is attributed to this application.
///
/// The chain at the bottom is the point: bundle, component, executable, process. A reader who
/// wants to check the claim can walk it in either direction — into the component the executable
/// belongs to, or out to the code signature that identifies it — and the evidence list says
/// which observations the claim actually rests on, including the ones that argue against it.
struct ProcessDetailInspector: View {
    let process: RunningProcess
    let session: LiveSession
    let application: InstalledApplication
    let show: (InspectionSection) -> Void
    let showComponent: (String) -> Void
    let dismiss: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                heading
                Divider()
                runtime
                Divider()
                identity
                Divider()
                relationship
                Divider()
                actions
            }
            .font(.callout)
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 132))
            .textSelection(.enabled)
            .padding(10)
        }
    }

    // MARK: Heading

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: process.classification.symbol).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(process.name).font(.title3.bold())
                Text("\(process.classification.rawValue) · PID \(process.pid, format: .number.grouping(.never))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Close", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }

    // MARK: Runtime

    private var runtime: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Runtime").font(.headline)
            LabeledContent("State") {
                Label(process.state.rawValue, systemImage: process.state.symbol)
                    .labelStyle(.titleAndIcon)
            }
            if let parent = parentProcess {
                LabeledContent("Parent") {
                    Text("\(parent.name) · PID \(parent.pid, format: .number.grouping(.never))")
                }
            } else {
                LabeledContent("Parent") {
                    Text(process.parentID == 1
                         ? "launchd · PID 1. Started or kept alive by the system rather than by the application."
                         : "PID \(process.parentID, format: .number.grouping(.never)), which is not a process of this application.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let start = process.startDate {
                LabeledContent("Started", value: start.formatted(date: .abbreviated, time: .standard))
            }
            if let uptime = process.uptime(at: session.processes.capturedAt) {
                LabeledContent("Uptime", value: LiveAnatomyRecorder.formatted(uptime))
            }
            LabeledContent("CPU") {
                HStack(spacing: 8) {
                    Text(session.cpuPercentage(for: process)
                        .map { String(format: "%.1f%% of one core", $0) } ?? "Not measured yet")
                    Sparkline(values: series.compactMap(\.cpuPercentage))
                        .frame(width: 70, height: 14)
                }
            }
            if let cpuTime = process.metrics.cpuTime {
                LabeledContent("Processor Time", value: LiveAnatomyRecorder.formatted(cpuTime))
            }
            if let footprint = process.metrics.physicalFootprintBytes {
                LabeledContent("Physical Footprint") {
                    HStack(spacing: 8) {
                        Text(bytes(footprint))
                        // Samples with no reading are left out rather than drawn on the floor,
                        // exactly as the CPU series above already does.
                        Sparkline(values: series.compactMap { $0.footprintBytes.map(Double.init) },
                                  tint: .purple)
                            .frame(width: 70, height: 14)
                    }
                }
            }
            if let resident = process.metrics.residentBytes {
                LabeledContent("Resident Memory", value: bytes(resident))
            }
            if let threads = process.metrics.threadCount {
                LabeledContent("Threads", value: "\(threads)")
            }
            if let read = process.metrics.diskReadBytes, let written = process.metrics.diskWriteBytes,
               read + written > 0 {
                LabeledContent("Disk", value: "\(bytes(read)) read · \(bytes(written)) written since launch")
            }
        }
    }

    // MARK: Identity

    private var identity: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Identity").font(.headline)
            LabeledContent("Executable") {
                Text(process.executableURL.path).font(.callout.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let component = process.component {
                LabeledContent("Bundle Component") {
                    Button(component) { showComponent(component) }
                        .buttonStyle(.link).multilineTextAlignment(.leading)
                }
            } else {
                LabeledContent("Bundle Component") {
                    Text("Outside the application bundle. What makes it this application's is below.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let architecture = process.architecture {
                LabeledContent("Architecture") {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(architecture.summary)
                        if architecture.isTranslated {
                            Text("macOS is translating Intel code to run on this Mac. Not a fault — worth knowing when comparing its speed with a native process.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if architecture.isInferred {
                            Text("Read from the slices its executable ships rather than from the process, which macOS does not report.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let bundleIdentifier = process.bundleIdentifier {
                LabeledContent("Bundle Identifier", value: bundleIdentifier)
            }
            if let signing = process.signingIdentifier {
                LabeledContent("Signing Identifier", value: signing)
            }
            if let team = process.teamIdentifier {
                LabeledContent("Team Identifier", value: team)
            }
            if let user = process.userName, let uid = process.uid {
                LabeledContent("User", value: "\(user) · UID \(uid)")
            }
        }
    }

    // MARK: Relationship

    private var relationship: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Why is this process related?").font(.headline)
            chain
            LabeledContent("Relationship", value: process.ownership.summary)
            LabeledContent("Confidence") {
                VStack(alignment: .leading, spacing: 2) {
                    Label(process.ownership.confidence.rawValue,
                          systemImage: process.ownership.confidence.symbol)
                        .labelStyle(.titleAndIcon)
                    Text(process.ownership.confidence.explanation)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(process.ownership.orderedEvidence) { piece in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: piece.polarity.symbol)
                        .foregroundStyle(piece.isAffirmative ? Color.secondary : Color.orange)
                        .frame(width: 14).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(piece.detail).fixedSize(horizontal: false, vertical: true)
                        Text("\(piece.kind.rawValue) · \(piece.strength.rawValue)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// The chain from the application to this process, which is the shape of the whole model:
    /// a component contains an executable, and a process is that executable running.
    private var chain: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(chainSteps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(String(repeating: "  ", count: index))
                    if index > 0 {
                        Text("↓ \(step.relation)").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(step.title).font(.callout.monospaced())
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }

    private var chainSteps: [(title: String, relation: String)] {
        var steps: [(String, String)] = [(application.url.lastPathComponent, "")]
        if let component = process.component {
            steps.append((component, "contains"))
            steps.append(("PID \(process.pid)", "running as"))
        } else {
            steps.append((process.executableURL.lastPathComponent,
                          process.ownership.confidence == .confirmed ? "uses" : "may use"))
            steps.append(("PID \(process.pid)", "running as"))
        }
        return steps.map { (title: $0.0, relation: $0.1) }
    }

    // MARK: Actions

    private var actions: some View {
        FlowLayout(spacing: 8, lineSpacing: 8) {
            Button("Show in Anatomy", systemImage: "point.3.filled.connected.trianglepath.dotted") {
                store.showInAnatomy(.process(process.pid))
            }
            if let component = process.component {
                Button("Show in Contents", systemImage: "list.bullet.indent") { showComponent(component) }
            }
            Button("Code Signature", systemImage: "signature") { show(.security) }
            Button("Entitlements", systemImage: "key") { show(.entitlements) }
            Button("Mach-O Analysis", systemImage: "cpu") { show(.components) }
            Button("Reveal Executable", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([process.executableURL])
            }
            Button("Copy PID", systemImage: "doc.on.doc") { copy("\(process.pid)") }
            Button("Copy Path", systemImage: "doc.on.doc") { copy(process.executableURL.path) }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: Helpers

    @Environment(ApplicationStore.self) private var store

    private var parentProcess: RunningProcess? {
        session.processes.processes.first { $0.pid == process.parentID }
    }

    private var series: [ResourceSample] { session.recorder.history(for: process) }

    private func bytes(_ value: UInt64) -> String {
        MemorySize.string(value)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
