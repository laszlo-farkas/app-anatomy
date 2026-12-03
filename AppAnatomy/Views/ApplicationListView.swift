import AppKit
import SwiftUI

struct ApplicationListView: View {
    @Environment(ApplicationStore.self) private var store
    @FocusState private var searchFocused: Bool

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            header
            searchField
            if isFiltered { activeFilter }
            list
            if !store.discoveryIssues.isEmpty { discoveryIssues }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { addBar }
        .navigationTitle(store.scope.title)
    }

    private var isFiltered: Bool {
        !store.searchText.isEmpty || store.scope != .all || !store.includeSystem
    }

    private var header: some View {
        @Bindable var store = store
        return HStack {
            Text(store.scope.title).font(.headline)
            Spacer()
            Picker("Sort By", selection: $store.sort) {
                ForEach(ApplicationSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
            .help("Sort applications")
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
    }

    private var searchField: some View {
        @Bindable var store = store
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search applications…", text: $store.searchText)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                // A placeholder is not a label: without this VoiceOver announces only
                // "text field" and gives no clue what typing here does.
                .accessibilityLabel("Search applications")
                .accessibilityHint("Filters the list by name or bundle identifier.")
            if !store.searchText.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { store.searchText = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            } else {
                Text("⌘K").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        .padding(.horizontal, 14).padding(.bottom, 10)
        .onKeyPress(.escape) {
            guard !store.searchText.isEmpty else { return .ignored }
            store.searchText = ""
            return .handled
        }
        .background {
            // The shortcut lives on a hidden button so it works from anywhere in the window.
            Button("Search Applications") { searchFocused = true }
                .keyboardShortcut("k").opacity(0).accessibilityHidden(true)
        }
    }

    private var activeFilter: some View {
        HStack {
            Text(store.searchText.isEmpty ? "Filtered library" : "Search: \(store.searchText)")
                .lineLimit(1).foregroundStyle(.secondary)
            Spacer()
            Button("Show All") { store.showAllApplications() }
                .help("Clear search and collection filters and show system apps")
        }
        .font(.caption).padding(.horizontal, 14).padding(.bottom, 10)
    }

    private var list: some View {
        @Bindable var store = store
        // Native list selection, so arrow keys and type-select work and the row uses
        // the system's own selection appearance rather than a painted background.
        return List(store.filteredApplications, selection: $store.selection) { app in
            HStack(spacing: 10) {
                AppIconView(applicationURL: app.url, size: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(app.fileName).fontWeight(.medium).lineLimit(1)
                    Text(app.displayVersion).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 2)
                if store.watchlist.contains(app.id) {
                    Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("On the Watchlist")
                }
            }
            .padding(.vertical, 3)
            .tag(app.id)
            .contextMenu {
                Button(store.watchlist.contains(app.id) ? "Remove from Watchlist" : "Add to Watchlist", systemImage: "star") {
                    store.toggleWatchlist(app.id)
                }
                Button("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([app.url])
                }
            }
        }
        .listStyle(.inset)
        .overlay { emptyState }
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.isLoading && store.applications.isEmpty {
            ProgressView("Finding applications…")
        } else if store.filteredApplications.isEmpty {
            ContentUnavailableView {
                Label("No Applications", systemImage: "app.dashed")
            } description: {
                Text(store.searchText.isEmpty
                     ? "No apps in this collection. Choose another collection or import an application."
                     : "Try another name or bundle identifier.")
            } actions: {
                Button("Inspect Application…") { store.chooseApplications() }
            }
        }
    }

    private var addBar: some View {
        HStack {
            Button("Inspect Application…", systemImage: "plus") { store.chooseApplications() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(store.isImporting)
                .help("Inspect an application from disk")
            Spacer()
            Text("\(store.filteredApplications.count) \(store.filteredApplications.count == 1 ? "app" : "apps")")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.bar)
    }

    private var discoveryIssues: some View {
        DisclosureGroup("\(store.discoveryIssues.count) discovery issues") {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(store.discoveryIssues.enumerated()), id: \.offset) { _, issue in
                        Text(issue).textSelection(.enabled)
                    }
                }
            }.frame(maxHeight: 100)
        }
        .font(.caption).padding(12)
    }
}
