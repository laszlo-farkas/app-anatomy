import SwiftUI

/// Separate archive selection; no app history, runtime or uninstall action.
struct DownloadsListView: View {
    @Environment(ApplicationStore.self) private var store
    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").font(.headline)
                Spacer()
                Button("Choose Folder…", systemImage: "folder") {
                    store.chooseDownloadsFolder()
                }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Choose a folder to list archives")
                Button("Refresh", systemImage: "arrow.clockwise") {
                    store.refreshDownloads()
                }.labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!store.hasDownloadsFolder || store.loadingDownloads)
            }.padding()
            TextField("Search downloads", text: $store.searchText)
                .textFieldStyle(.roundedBorder).padding(.horizontal).padding(.bottom, 8)
            if store.loadingDownloads && store.filteredDownloads.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.filteredDownloads.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle", description:
                    Text(store.downloadsPartial ? "The folder could not be fully listed. Choose an archive directly." : "Choose a folder or select a ZIP, DMG or PKG directly."))
            } else {
                List(selection: $store.packageToInspect) {
                    ForEach(store.filteredDownloads) { item in
                        HStack(spacing: 10) {
                            Image(systemName: "shippingbox").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).lineLimit(1)
                                Text("\(item.format) · \(FileSize.string(item.size))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.tag(item.id)
                    }
                }
            }
            if store.loadingDownloads && !store.filteredDownloads.isEmpty {
                ProgressView().controlSize(.small).padding(.bottom, 4)
            }
            if store.downloadsPartial {
                Text("Partial folder listing · choose a file directly if needed.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
            }
            HStack {
                Button("Inspect Download…", systemImage: "plus") { store.choosePackage() }
                Spacer()
                Text("\(store.downloads.count) archives").font(.caption).foregroundStyle(.secondary)
            }.padding(10)
        }
        .navigationTitle("Downloads")
    }
}
