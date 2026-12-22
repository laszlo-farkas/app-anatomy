import Foundation

enum ApplicationScope: Hashable, Sendable {
    case all, system, user, recent, watchlist, running, uninstall, downloads, category(String)
    var title: String {
        switch self {
        case .all: "Applications"
        case .system: "System Apps"
        case .user: "User Apps"
        case .recent: "Recently Inspected"
        case .watchlist: "Watchlist"
        case .running: "Running Apps"
        case .uninstall: "Uninstall Helper"
        case .downloads: "Downloads"
        case .category(let category): Self.categoryTitle(category)
        }
    }
    static func categoryTitle(_ value: String) -> String {
        value.replacingOccurrences(of: "public.app-category.", with: "")
            .replacingOccurrences(of: "-", with: " ").capitalized
    }
}

enum ApplicationSort: String, CaseIterable, Sendable {
    case name = "Name", bundleIdentifier = "Bundle Identifier", recent = "Recently Inspected"
}

struct ApplicationFilter {
    static func apply(_ apps: [InstalledApplication], scope: ApplicationScope, search: String,
                      sort: ApplicationSort, includeSystem: Bool, recent: [URL], watchlist: Set<URL>,
                      running: Set<String> = []) -> [InstalledApplication] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            guard includeSystem || !app.isSystemApp else { return false }
            let matches: Bool
            switch scope {
            case .all: matches = true
            case .system: matches = app.isSystemApp
            case .user: matches = !app.isSystemApp
            case .recent: matches = recent.contains(app.id)
            case .watchlist: matches = watchlist.contains(app.id)
            case .running: matches = running.contains(app.canonicalPath)
            // The helper is a way into the leftover view, not a narrower library.
            case .uninstall: matches = true
            case .downloads: matches = false
            case .category(let category): matches = app.category == category
            }
            return matches && (query.isEmpty || app.matchesSearch(query))
        }.sorted { lhs, rhs in
            if sort == .recent || scope == .recent {
                let left = recent.firstIndex(of: lhs.id) ?? Int.max
                let right = recent.firstIndex(of: rhs.id) ?? Int.max
                if left != right { return left < right }
            }
            if sort == .bundleIdentifier {
                let comparison = (lhs.bundleIdentifier ?? "").localizedStandardCompare(rhs.bundleIdentifier ?? "")
                if comparison != .orderedSame { return comparison == .orderedAscending }
            }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.url.path < rhs.url.path : comparison == .orderedAscending
        }
    }
}
