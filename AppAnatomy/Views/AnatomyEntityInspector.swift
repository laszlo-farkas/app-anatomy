import AppKit
import SwiftUI

/// One thing in the application, what is known about it, and everything it is connected to.
///
/// Three questions, in the order a reader asks them. What is this? Why is it part of the
/// application? What is it connected to? The second is the one no inspector answers on its own,
/// and it is answered with the chain back to the application and the weakest link in it — a file
/// reached through a resemblance is a `possible` part of the application however certain every
/// other step is, and saying so is the difference between a safe uninstall and a destructive one.
struct AnatomyEntityInspector: View {
    let anatomy: ApplicationAnatomy
    let entity: AnatomyEntity
    let select: (AnatomyEntity.ID) -> Void
    let selectRelationship: (AnatomyRelationship.ID) -> Void
    let focus: (AnatomyEntity.ID) -> Void
    /// Reveals the matching component in the Contents and Components lists, where there is one.
    let reveal: (String) -> Void
    var allowsReveal = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heading
                actions
                Divider()
                facts
                if let explanation = anatomy.explain(entity.id), !explanation.chain.isEmpty {
                    Divider()
                    why(explanation)
                }
                if !entity.conflicts.isEmpty {
                    Divider()
                    conflicts
                }
                Divider()
                relationships
            }
            .font(.callout)
            .labeledContentStyle(InspectionFieldStyle(labelWidth: 108))
            .textSelection(.enabled)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Heading

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entity.type.symbol)
                .font(.title2).foregroundStyle(.secondary).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entity.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(entity.type.rawValue).font(.caption).foregroundStyle(.secondary)
                if let subtitle = entity.subtitle, subtitle != entity.type.rawValue {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Focus", systemImage: "scope") { focus(entity.id) }
                .help("Show only this component and what it is connected to")
            if allowsReveal, let componentID = entity.componentID, componentID != "." {
                Button("Reveal", systemImage: "list.bullet.indent") { reveal(componentID) }
                    .help("Select this component in the Contents and Components lists")
            }
            if let url = entity.url {
                Button("Show in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .help(url.path)
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderless).font(.caption).labelStyle(.titleAndIcon)
    }

    // MARK: What is known

    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let bytes = entity.bytes {
                LabeledContent("Size") {
                    Text(FileSize.string(bytes))
                }
            }
            if entity.memberCount > 1 {
                LabeledContent("Stands for") { Text("\(entity.memberCount) items") }
            }
            if let path = entity.identity.canonicalPath {
                LabeledContent("Path") {
                    Text(path).font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let identifier = entity.identity.identifier {
                LabeledContent("Identifier") {
                    Text(identifier).font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Attributes carry the analyzer that established them, so two answers to the same
            // question can both be shown rather than one quietly winning.
            ForEach(entity.attributes) { attribute in
                LabeledContent(attribute.name) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attribute.value).fixedSize(horizontal: false, vertical: true)
                        Text(attribute.source.rawValue).font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            LabeledContent("Analysis") {
                Label(entity.analysisState.rawValue, systemImage: entity.analysisState.symbol)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    // MARK: Why it is here

    private func why(_ explanation: ApplicationAnatomy.Explanation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Why is this part of the application?").font(.headline)
            Text(explanation.summary)
                .font(.caption).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: explanation.confidence.symbol).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("\(explanation.confidence.rawValue) — a chain is only as strong as its weakest link.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var conflicts: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Two inspectors disagree", systemImage: "arrow.triangle.branch")
                .font(.headline)
            ForEach(entity.conflicts, id: \.self) { name in
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.caption.weight(.medium))
                    ForEach(entity.attributes(named: name)) { attribute in
                        Text("\(attribute.value) — \(attribute.source.rawValue)")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Both answers are kept. Neither was chosen for you.")
                .font(.caption).foregroundStyle(.tertiary)
        }
    }

    // MARK: Connections

    private var relationships: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Relationships").font(.headline)
            let outgoing = anatomy.outgoing(from: entity.id)
            let incoming = anatomy.incoming(to: entity.id)
            if outgoing.isEmpty, incoming.isEmpty {
                Text("Nothing is connected to this. That usually means a filter is hiding it rather than that it stands alone.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            group(outgoing, heading: { $0.type.rawValue }, other: \.target)
            group(incoming, heading: { $0.type.inverseLabel }, other: \.source)
        }
    }

    /// Relationships gathered under the label they read as from this end.
    private func group(_ relationships: [AnatomyRelationship],
                       heading: (AnatomyRelationship) -> String,
                       other: KeyPath<AnatomyRelationship, AnatomyEntity.ID>) -> some View {
        var order: [String] = []
        var grouped: [String: [AnatomyRelationship]] = [:]
        for relationship in relationships {
            let label = heading(relationship)
            if grouped[label] == nil { order.append(label) }
            grouped[label, default: []].append(relationship)
        }
        return ForEach(order, id: \.self) { label in
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                ForEach(grouped[label] ?? []) { relationship in
                    row(relationship, other: relationship[keyPath: other])
                }
            }
        }
    }

    private func row(_ relationship: AnatomyRelationship, other: AnatomyEntity.ID) -> some View {
        let entity = anatomy.entity(other)
        return HStack(spacing: 8) {
            Button {
                select(other)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: entity?.type.symbol ?? "questionmark")
                        .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                    Text(entity?.title ?? other).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button {
                selectRelationship(relationship.id)
            } label: {
                Label(relationship.confidence.rawValue, systemImage: relationship.confidence.symbol)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(relationship.confidence == .confirmed ? Color.secondary : Color.orange)
            }
            .buttonStyle(.plain)
            .help("\(relationship.confidence.rawValue) — \(relationship.reason)")
            .accessibilityLabel("Why: \(relationship.confidence.rawValue). \(relationship.reason)")
        }
        .font(.callout)
    }
}
