import SwiftUI

/// The libraries a binary loads, grouped by where they come from.
///
/// The grouping is the point: what an application ships, what it reaches for outside itself and
/// what macOS provides are three different answers, and only the first two are anyone's choice.
/// Each row can be opened to show how its install name was followed to a file, so the
/// classification can be checked rather than believed.
struct BinaryDependencyList: View {
    let slice: MachOBinary.Slice
    @Binding var search: String
    /// Opens another binary's analysis, when the dependency resolves to one we can read.
    var open: ((URL) -> Void)?

    private var matching: [MachOBinary.Dependency] {
        slice.dependencies.filter {
            search.isEmpty || $0.installName.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        GroupBox("Linked Libraries (\(slice.dependencies.count))") {
            VStack(alignment: .leading, spacing: 14) {
                if slice.dependencies.count > 8 {
                    TextField("Filter by name", text: $search).textFieldStyle(.roundedBorder)
                }
                if slice.dependencies.isEmpty {
                    Text("This slice links no dynamic libraries.").foregroundStyle(.secondary)
                } else if matching.isEmpty {
                    Text("No linked library matches “\(search)”.").foregroundStyle(.secondary)
                }
                ForEach(MachOBinary.Dependency.Classification.ordered, id: \.self) { classification in
                    let group = matching.filter { $0.classification == classification }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(classification.group) (\(group.count))")
                                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            ForEach(group) { row($0) }
                        }
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ dependency: MachOBinary.Dependency) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Install Name", value: dependency.installName)
                LabeledContent("Resolved To", value: dependency.resolvedPath ?? "No file reached on this Mac")
                LabeledContent("Type", value: dependency.classification.rawValue)
                LabeledContent("Required", value: dependency.isWeak ? "No — loaded weakly" : "Yes")
                LabeledContent("Link Kind", value: dependency.kind.rawValue)
                LabeledContent("Current Version", value: dependency.currentVersion)
                LabeledContent("Compatibility Version", value: dependency.compatibilityVersion)
                if !dependency.resolution.isEmpty {
                    DisclosureGroup("Show Resolution") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(dependency.resolution.enumerated()), id: \.offset) { _, step in
                                Label(step, systemImage: "arrow.turn.down.right")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption)
                }
                if let open, let path = dependency.resolvedPath, dependency.classification != .unresolved {
                    Button("Open Binary Anatomy", systemImage: "cube.transparent") {
                        open(URL(fileURLWithPath: path))
                    }
                    .buttonStyle(.link).font(.callout)
                }
            }
            .font(.callout)
            .padding(.vertical, 6)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(dependency.name).font(.callout)
                if dependency.isWeak { Text("Weak").font(.caption).foregroundStyle(.secondary) }
                if dependency.kind == .reExported {
                    Text("Re-exported").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if dependency.classification == .unresolved {
                    Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                        .help("The install name did not lead to a file on this Mac.")
                }
            }
        }
    }
}

/// Where dyld looks when an install name starts with `@rpath`.
struct BinarySearchPathList: View {
    let slice: MachOBinary.Slice

    var body: some View {
        if !slice.runtimeSearchPaths.isEmpty {
            GroupBox("Runtime Search Paths (\(slice.runtimeSearchPaths.count))") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(slice.runtimeSearchPaths) { path in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(path.path).font(.callout.monospaced())
                            Text(path.expanded.map { path.exists ? $0 : "\($0) — no such folder" }
                                ?? "Cannot be expanded from this binary's location")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Text("Each LC_RPATH entry is a folder dyld searches when an install name begins with @rpath.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
