import AppKit
import SwiftUI

/// The application in five answers: what it is, who made it, what it can reach, what is inside
/// it, and what was observed while inspecting it.
///
/// Every line here was established by an inspector and carries that inspector's name, its
/// confidence and the sentence that has to be read with it. Nothing is scored, rated or judged —
/// the closing line says so, and the model has nowhere to put a verdict even if somebody wanted
/// one.
///
/// The layout adapts rather than sitting in two fixed columns. A small application produced a
/// tall empty gutter in the design mockups, and a wide window wasted the right-hand half on a
/// large one, so the bands flow into as many columns as the width allows.
struct OverviewView: View {
    let application: InstalledApplication?
    let report: AnatomyReport?
    /// Whether the file scan that produces `report` is still running, so a band waiting on it
    /// can say it is being read rather than that it could not be established.
    var isScanning = false
    let inspectedSignature: CodeSignature?
    /// The panes' own sessions, shared rather than duplicated: each already caches its analysis,
    /// so asking here populates the pane the reader visits next instead of repeating its work.
    let bundleSession: BundleSession
    let privacySession: PrivacySession
    let entitlementsSession: EntitlementsSession
    /// Where to send somebody when a statement's proof lives in another pane.
    var show: ((InspectionSection) -> Void)?
    var downloadedOverview: ApplicationOverview? = nil

    @State private var live = LiveSession()
    @State private var signatureSession = SignatureSession()
    @State private var sampled: URL?
    @State private var expanded: Set<String> = []
    /// The width the bands have to share, measured rather than guessed.
    @State private var width: CGFloat = 0
    /// True until this view's own pass over the inspectors has finished.
    @State private var loading = true

    private var overview: ApplicationOverview {
        if let downloadedOverview { return downloadedOverview }
        var builder = ApplicationOverviewBuilder(application: application)
        builder.bundle = describes(bundleSession.anatomy?.url) ? bundleSession.anatomy : nil
        builder.signature = describes(signatureSession.anatomy?.url) ? signatureSession.anatomy : nil
        builder.privacy = describes(privacySession.inspection?.url) ? privacySession.inspection : nil
        builder.entitlements = describes(entitlementsSession.inspection?.url)
            ? entitlementsSession.inspection : nil
        builder.processes = live.hasSampled ? live.processes : nil
        builder.openFiles = live.hasSampled ? live.openFiles : nil
        builder.hasSampledRuntime = live.hasSampled
        return builder.build()
    }

    /// The bands whose inputs are still being read.
    ///
    /// A band with nothing in it yet says "this could not be established", which is the right
    /// sentence for a reading that finished with no answer and the wrong one for a reading that
    /// is still running. Being still running is a fact about this window rather than about the
    /// application, so it is answered here rather than in the model.
    private func isWorking(_ band: OverviewBand) -> Bool {
        // While the first pass is running, every unanswered band is one that is about to be
        // answered. Saying "could not be established" about a reading that has not been started
        // yet is the same mistake as saying it about one still running.
        if downloadedOverview != nil { return false }
        return (loading && band.absence != nil) || working.contains(band.kind)
    }

    private var working: Set<OverviewBand.Kind> {
        var kinds: Set<OverviewBand.Kind> = []
        if bundleSession.isAnalyzing || isScanning
            || (report != nil && !describes(bundleSession.anatomy?.url)) {
            kinds.insert(.identity)
            kinds.insert(.makeUp)
        }
        if signatureSession.isAnalysing { kinds.insert(.trust) }
        if privacySession.isInspecting || entitlementsSession.isInspecting { kinds.insert(.reach) }
        if live.isSampling { kinds.insert(.rightNow) }
        return kinds
    }

    /// Whether a reading is about the application on screen.
    ///
    /// The panes' sessions outlive a selection, and each holds the last application it was asked
    /// about. Without this check the Overview shows the application the reader looked at *before*
    /// — which it did, and which is the one failure mode that makes every statement here worse
    /// than useless: 1Password's portrait with Terminal's entitlement counts in it.
    private func describes(_ url: URL?) -> Bool {
        guard let url, let application else { return false }
        return url.canonicalPath == application.canonicalPath
    }

    var body: some View {
        ScrollView {
            let model = overview
            VStack(alignment: .leading, spacing: 22) {
                // One sample, taken once: the Overview consumes what the inspectors produced
                // and asks the runtime for one reading of its own rather than polling.
                bandColumns(model, count: columnCount)
                footer
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Asked again when the signature arrives, exactly as the two panes do. Both readings are
        // better with it — without a signature the privacy inspection sees fewer capabilities —
        // and a summary that quietly reports less than the pane it links to is worse than slow.
        // The sessions skip a request they have already answered, so this costs one pass, not two.
        .task(id: "\(application?.id.path ?? "downloaded"):\(inspectedSignature == nil ? "unsigned" : "signed")") {
            guard downloadedOverview == nil, let application else { return }
            await privacySession.inspect(application.url, signature: inspectedSignature)
            await entitlementsSession.inspect(application.url, signature: inspectedSignature)
        }
        // The bundle analysis needs the file scan, which finishes after this view appears — so
        // it is asked for when the scan lands rather than once, early, when it is not there.
        .task(id: report?.root.url) {
            guard downloadedOverview == nil, let report, !describes(bundleSession.anatomy?.url) else { return }
            await bundleSession.analyze(report: report, signature: inspectedSignature)
        }
        .task(id: application?.id) {
            guard downloadedOverview == nil, let application, sampled != application.id else { return }
            sampled = application.id
            loading = true
            defer { loading = false }
            live.reset()
            // This view's own signature session, shared through the signature cache with the
            // Code Signature pane rather than duplicated.
            await signatureSession.inspect(application.url)
            // One runtime reading, not a polling loop: the Overview is a portrait rather than
            // a monitor, and the panes that watch are the ones that should watch.
            await live.sampleEverything(LiveTarget(application,
                                                   executableName: report?.metadata?.executable))
        }
    }

    // MARK: Layout

    /// How many columns the width allows, measured rather than guessed.
    ///
    /// `ViewThatFits` is the obvious tool and the wrong one here: it measures each candidate's
    /// ideal width, and a band containing a paragraph of limitation reports an ideal width of
    /// the whole paragraph on one line. Every multi-column candidate then looks far too wide and
    /// the layout collapses to one column in a window with room for three.
    private var columnCount: Int {
        let usable = width - 48   // the padding this view puts around itself
        return max(1, min(3, Int(usable / 340)))
    }

    /// The bands dealt into columns, each column its own stack.
    ///
    /// Not a grid. A grid makes every cell in a row as tall as the tallest one in it, so a short
    /// Identity beside a long Trust leaves a hole the height of the difference — which is the
    /// dead space this layout exists to avoid. Dealing the bands down the columns instead lets
    /// each one end where it ends.
    ///
    /// Filled column by column rather than dealt round-robin, so the reading order down a column
    /// is the order of the questions: what is it, who made it, what can it reach.
    private func bandColumns(_ model: ApplicationOverview, count: Int) -> some View {
        let bands = model.populatedBands
        let perColumn = Int((Double(bands.count) / Double(count)).rounded(.up))
        return HStack(alignment: .top, spacing: 26) {
            ForEach(0..<count, id: \.self) { index in
                let start = min(index * perColumn, bands.count)
                let end = min(start + perColumn, bands.count)
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(bands[start..<end]) { band in
                        BandView(band: band, expanded: $expanded, show: show,
                                 isWorking: isWorking(band))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Each column is one container, so a reader moving through the page hears a
                // column at a time. Without this, macOS orders the elements by where they sit on
                // screen and the two columns interleave: Identity, Make-up, Architecture,
                // Components it ships — every second sentence about a different question.
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var footer: some View {
        Text("Everything above is a reading, with the inspector that made it. Nothing here is a score, a rating or a judgement of the application.")
            .font(.caption2).foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }
}

// MARK: - Band

private struct BandView: View {
    let band: OverviewBand
    @Binding var expanded: Set<String>
    var show: ((InspectionSection) -> Void)?
    /// Whether the reading this band waits on is still running.
    var isWorking = false

    /// The pane most of this band's statements are proved in, where there is one.
    ///
    /// Hoisted out of the rows deliberately. Five statements read from one signature produced
    /// five identical "Code Signature Inspector" links, which is five times as much link as
    /// information; the band carries it once, and a statement only shows its own when it is
    /// proved somewhere else.
    private var sharedDestination: InspectionDestination? {
        // Counted in reading order and tie-broken by first appearance. A dictionary's own order
        // would decide ties, which means two runs of one application could hoist different links
        // and move the per-statement ones around under the reader.
        var order: [InspectionDestination] = []
        var counts: [InspectionDestination: Int] = [:]
        for destination in band.statements.compactMap(\.destination) {
            if counts[destination] == nil { order.append(destination) }
            counts[destination, default: 0] += 1
        }
        let ranked = order.max { counts[$0]! < counts[$1]! }
        guard let ranked, counts[ranked]! > 1 else { return nil }
        return ranked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: band.kind.symbol).font(.caption)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
                Text(band.kind.rawValue.uppercased())
                    .font(.caption.weight(.semibold)).tracking(0.6)
                    .foregroundStyle(.secondary)
                if isWorking { ProgressView().controlSize(.small).scaleEffect(0.7) }
                Spacer(minLength: 8)
                if let sharedDestination, let show {
                    Button(sharedDestination.invitation) {
                        show(InspectionSection(sharedDestination))
                    }
                    .buttonStyle(.link).font(.caption)
                    // The invitation is already a verb phrase, so it is both the label and what
                    // VoiceOver announces: "View open files", not "Open Open Files".
                    .accessibilityLabel(sharedDestination.invitation)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(band.kind.rawValue). \(band.kind.question)")
            .accessibilityAddTraits(.isHeader)
            .help(band.kind.question)

            if isWorking, band.absence != nil {
                // Still being read. Saying so is not an absence — the question has not been
                // answered either way yet, and "could not be established" would be a verdict on
                // a reading that is still running.
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).scaleEffect(0.8)
                    Text("Being read now.").font(.callout).foregroundStyle(.secondary)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(band.kind.rawValue). Being read now.")
            } else if let absence = band.absence {
                // A band with no subject says so in a sentence. There is deliberately no way to
                // render this as a row of zeros.
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: absence.reason.symbol)
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(absence.explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 7))
                .accessibilityElement(children: .combine)
                // The explanation already opens with the reason's own sentence, so the label is
                // not repeated: "Right now. Not Applicable. This does not apply here…" says the
                // same thing twice before it says anything.
                .accessibilityLabel("\(band.kind.rawValue). \(absence.explanation)")
            } else {
                // Space between statements rather than inside them, so a claim, its value and
                // its qualification read as one block instead of three stacked lines.
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(band.statements) { statement in
                        StatementView(statement: statement, expanded: $expanded, show: show,
                                      bandDestination: sharedDestination)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Statement

private struct StatementView: View {
    let statement: OverviewStatement
    @Binding var expanded: Set<String>
    var show: ((InspectionSection) -> Void)?
    /// Where the band as a whole leads, so a statement that leads there says nothing extra.
    var bandDestination: InspectionDestination?

    private var isExpanded: Bool { expanded.contains(statement.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if statement.standing == .absent {
                    Image(systemName: "minus.circle").font(.caption2)
                        .foregroundStyle(.tertiary).accessibilityHidden(true)
                }
                Text(statement.text)
                    .font(statement.standing == .notable ? .callout.weight(.medium) : .callout)
                    // A statement with no value of its own is a detail of the one above it —
                    // the component breakdown under the component count, the named areas under
                    // the count of areas. Same size, so it stays readable; less contrast, so
                    // the counts win the first glance.
                    .foregroundStyle(statement.value == nil ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let value = statement.value {
                    // The answer is what somebody came for, so it is the heaviest thing in the
                    // row whether or not the statement is one to read first. `notable` still
                    // reads louder, but a plain fact no longer sits at the weight of a caveat.
                    Text(value)
                        .font(statement.standing == .notable
                              ? .title3.weight(.semibold) : .body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(statement.standing == .absent ? .secondary : .primary)
                }
                reasoning
            }
            // The limitation sits directly under the statement it qualifies, never behind a
            // disclosure: a reader who does not open anything must still not be misled.
            if let limitation = statement.limitation {
                Text(limitation).font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            controls
            if isExpanded { evidence }
        }
        // One element per statement, so a reader hears the claim, its value and its limitation
        // as one sentence — but `combine` rather than `ignore`, which keeps the drill-down and
        // the disclosure reachable.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(statement.accessibilityLabel))
    }

    @ViewBuilder
    private var controls: some View {
        HStack(spacing: 12) {
            if let destination = statement.destination, destination != bandDestination, let show {
                Button(destination.invitation) { show(InspectionSection(destination)) }
                    .buttonStyle(.link).font(.caption2)
                    .accessibilityLabel(destination.invitation)
            }
            Spacer(minLength: 0)
        }
    }

    /// The way into the reasoning, kept as quiet as it can be without being hidden.
    ///
    /// It used to be the word "Why" in link blue on every statement with evidence, which put a
    /// column of bright text beside every fact and made the explanation compete with the thing
    /// it explains. A symbol at the end of the value line says the same thing at a tenth of the
    /// volume. Always present, never on hover only: an affordance that appears when the pointer
    /// arrives cannot be found by somebody who is not using a pointer.
    @ViewBuilder
    private var reasoning: some View {
        if statement.confidence != nil {
            Button {
                if isExpanded { expanded.remove(statement.id) } else { expanded.insert(statement.id) }
            } label: {
                Image(systemName: isExpanded ? "info.circle.fill" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(isExpanded ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Hide how this was established" : "Why this is known")
            .accessibilityLabel(isExpanded ? "Hide reasoning" : "Why")
        }
    }

    @ViewBuilder
    private var evidence: some View {
        if let confidence = statement.confidence {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Established by", value: statement.source.rawValue)
                LabeledContent("Confidence", value: confidence.level.rawValue)
                ForEach(confidence.evidence) { record in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(record.detail).fixedSize(horizontal: false, vertical: true)
                        Text([record.kind.rawValue, record.strength.rawValue,
                              record.origin?.rawValue].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.tertiary)
                    }
                }
                Text(confidence.level.explanation).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.caption2)
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 100))
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
        }
    }
}
