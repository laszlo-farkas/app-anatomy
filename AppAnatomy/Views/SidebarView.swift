import AppKit
import SwiftUI

struct SidebarView: View {
    @Environment(ApplicationStore.self) private var store

    var body: some View {
        @Bindable var store = store
        List(selection: $store.scope) {
            Section("Library") {
                destination(.all, "square.grid.2x2")
                destination(.system, "apple.logo")
                destination(.user, "person.crop.square")
                destination(.recent, "clock")
                destination(.watchlist, "star")
                destination(.running, "bolt")
                destination(.downloads, "arrow.down.circle")
                // A library-wide destination that opens each app on its leftover files.
                Label("Uninstall Helper", systemImage: "trash")
                    .tag(ApplicationScope.uninstall)
            }
            if !store.categories.isEmpty {
                Section("Categories") {
                    ForEach(store.categories, id: \.self) { category in
                        destination(.category(category), "folder")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("App Anatomy")
        .safeAreaInset(edge: .top, spacing: 0) { branding }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                SettingsLink { Label("Settings", systemImage: "gearshape") }
                    .buttonStyle(.plain)
                Spacer()
            }
            .padding()
            // The list scrolls underneath the inset rather than stopping above it, so the bar
            // has to be opaque: without this the last category is drawn through "Settings".
            .background(.bar)
        }
        // Deliberately no side effect on the detail section. The library answers "which
        // applications"; what to look at about one of them is the detail's own question, and a
        // scope that silently changed panes was the only place in the product that mixed them.
    }

    private var branding: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("App Anatomy").font(.headline)
                Text("See what's inside your Mac apps.")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    /// A destination with its count, omitted when there is nothing to count yet.
    private func destination(_ scope: ApplicationScope, _ symbol: String) -> some View {
        let count = store.count(for: scope)
        return Label(scope.title, systemImage: symbol)
            .badge(count == 0 ? 0 : count)
            .tag(scope)
            .accessibilityLabel(count == 0 ? scope.title : "\(scope.title), \(count) \(scope == .downloads ? "archives" : "applications")")
    }
}
