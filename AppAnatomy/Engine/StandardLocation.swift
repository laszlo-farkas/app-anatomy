import Foundation

/// Where the standard places on a Mac are.
///
/// Nothing more than that. This table says that `~/Library/Application Support` is the user's
/// Application Support folder and where it is on this machine; it does not say that anything
/// found there belongs to anybody, is safe to remove, or is worth showing. Two inspectors ask it
/// the same question — *where is this* — and answer two different questions of their own from
/// the reply: the uninstall scan asks where an application's leftovers might live, and the file
/// inspector asks where an observed path is. Those are different questions and they keep their
/// own vocabularies; what they no longer keep is their own copy of the paths.
///
/// It replaces three private prefix lists that had already drifted apart. Deliberately
/// absent, and to stay absent: ownership, confidence, deletion policy, uninstall bearing, and
/// any notion of what a location *means*. Those belong to whoever is asking.
enum StandardLocation {
    /// Whose copy of a place this is. The same folder name exists under the user's library,
    /// the local one and the system's, and they are not interchangeable.
    enum Domain: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
        /// Inside the current user's home folder.
        case user = "User"
        /// Machine-wide, under `/Library`, and shared by every user of this Mac.
        case local = "Local"
        /// Owned by macOS itself.
        case system = "System"
    }

    /// Which standard place this is.
    enum Kind: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
        case applicationSupport = "Application Support"
        case caches = "Caches"
        case preferences = "Preferences"
        case preferencesByHost = "Per-Host Preferences"
        case containers = "Containers"
        case groupContainers = "Group Containers"
        case logs = "Logs"
        case savedApplicationState = "Saved Application State"
        case httpStorage = "HTTP Storage"
        case webKitStorage = "WebKit Storage"
        case launchAgents = "Launch Agents"
        case launchDaemons = "Launch Daemons"
        case privilegedHelperTools = "Privileged Helper Tools"
        /// A library folder itself, for a path inside one that matches nothing more specific.
        case library = "Library"
        case applications = "Applications"
        /// The current user's home folder.
        case home = "Home"
        /// `/tmp` and friends: world-writable scratch space.
        case temporary = "Temporary"
        /// `/private/var/folders`, where macOS gives each user their own cache and scratch area.
        case perUserTemporary = "Per-User Temporary"
        /// The sealed system volume.
        case systemVolume = "System"
        /// The Unix system directories macOS ships and manages.
        case unixSystem = "Unix System"
        /// Device nodes.
        case devices = "Devices"
        /// System databases and machine state.
        case systemDatabase = "System Database"
        /// Where software that is not part of macOS installs itself: Homebrew, MacPorts,
        /// `/usr/local`. Managed by whoever put it there, which is not Apple and not this app.
        case localSoftware = "Local Software"
        /// The mount point. What is mounted under it may be a disk, a disk image, a network
        /// share or anything else the system can mount.
        case volumes = "Volumes"
    }

    /// One standard place, resolved once.
    struct Place: Sendable, Equatable {
        let kind: Kind
        let domain: Domain
        /// The path as it is written, which is what a scan walks.
        let url: URL
        /// The canonical path with a trailing separator, resolved when the table was built.
        ///
        /// Resolved once, here, and never again per path examined. `/tmp` is a symbolic link to
        /// `/private/tmp` and the kernel reports descriptors under the latter, so a comparison
        /// against the written form alone would miss every temporary file on the machine.
        let canonicalPrefix: String
        /// The written path with a trailing separator.
        ///
        /// Kept alongside the canonical one so that both forms are recognised. Descriptor paths
        /// arrive canonical, but a path written by hand — in a test, in a report being read back
        /// — is as likely to say `/tmp` as `/private/tmp`, and both name the same place.
        let writtenPrefix: String

        init(kind: Kind, domain: Domain, url: URL) {
            self.kind = kind
            self.domain = domain
            self.url = url
            canonicalPrefix = url.canonicalPrefix
            let written = url.standardizedFileURL.path
            writtenPrefix = written.hasSuffix("/") ? written : written + "/"
        }

        /// Whether a path is this place or inside it, in either form of its name.
        func contains(_ path: String) -> Bool {
            StandardLocation.contains(canonicalPrefix, path)
                || (writtenPrefix != canonicalPrefix && StandardLocation.contains(writtenPrefix, path))
        }

        /// How many path components deep the place sits, which is what makes one match more
        /// specific than another. Measured on the canonical form, so that the depth of `/tmp`
        /// is the depth of the place it names.
        var depth: Int { canonicalPrefix.split(separator: "/").count }
    }

    // MARK: The table

    /// Every standard place, most specific first.
    ///
    /// Built once. Each entry resolves a path through `realpath`, and doing that per descriptor
    /// would turn a classification into filesystem work — which is exactly what an inspector
    /// reading a snapshot of descriptors must not do.
    static let all: [Place] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        func user(_ path: String, _ kind: Kind) -> Place {
            Place(kind: kind, domain: .user, url: home.appending(path: "Library/\(path)"))
        }
        func local(_ path: String, _ kind: Kind) -> Place {
            Place(kind: kind, domain: .local, url: URL(fileURLWithPath: "/Library/\(path)"))
        }
        func system(_ path: String, _ kind: Kind) -> Place {
            Place(kind: kind, domain: .system, url: URL(fileURLWithPath: path))
        }

        var places: [Place] = [
            user("Application Support", .applicationSupport),
            user("Caches", .caches),
            user("Preferences/ByHost", .preferencesByHost),
            user("Preferences", .preferences),
            user("Containers", .containers),
            user("Group Containers", .groupContainers),
            user("Logs", .logs),
            user("Saved Application State", .savedApplicationState),
            user("HTTPStorages", .httpStorage),
            user("WebKit", .webKitStorage),
            user("LaunchAgents", .launchAgents),
            Place(kind: .library, domain: .user, url: home.appending(path: "Library")),
            Place(kind: .applications, domain: .user, url: home.appending(path: "Applications")),
            Place(kind: .home, domain: .user, url: home),

            local("Application Support", .applicationSupport),
            local("Caches", .caches),
            local("Preferences", .preferences),
            local("Logs", .logs),
            local("PrivilegedHelperTools", .privilegedHelperTools),
            local("LaunchAgents", .launchAgents),
            local("LaunchDaemons", .launchDaemons),
            Place(kind: .library, domain: .local, url: URL(fileURLWithPath: "/Library")),

            system("/Applications", .applications),
            system("/System", .systemVolume),
            system("/private/var/folders", .perUserTemporary),
            system("/private/var/db", .systemDatabase),
            system("/private/etc", .unixSystem),
            system("/usr/local", .localSoftware),
            system("/opt", .localSoftware),
            system("/usr", .unixSystem),
            system("/bin", .unixSystem),
            system("/sbin", .unixSystem),
            system("/dev", .devices),
            system("/Volumes", .volumes),
            system("/private/tmp", .temporary),
            system("/private/var/tmp", .temporary),
        ]
        // `/tmp` and `/var/tmp` are links to their `/private` forms. Both are listed, because a
        // place is recognised by either of its names and the two entries differ only in which
        // name they carry.
        for path in ["/tmp", "/var/tmp"] {
            places.append(Place(kind: .temporary, domain: .system, url: URL(fileURLWithPath: path)))
        }
        // Most specific first, so the first match is the right one. Ties are broken by the path
        // itself, so the table is the same on every run.
        return places.sorted {
            $0.depth != $1.depth ? $0.depth > $1.depth : $0.canonicalPrefix < $1.canonicalPrefix
        }
    }()

    // MARK: Asking

    /// The most specific standard place containing a path, or `nil` for somewhere unrecognised.
    ///
    /// Lexical only. The path handed in is already what the kernel resolved a descriptor to, and
    /// resolving it a second time would be asking the filesystem a question at a later moment
    /// about a name that may since have changed — which is how a classification stops describing
    /// the thing that was observed.
    static func place(containing path: String) -> Place? {
        all.first { $0.contains(path) }
    }

    /// One named place, when this Mac has it.
    static func place(_ kind: Kind, in domain: Domain) -> Place? {
        all.first { $0.kind == kind && $0.domain == domain }
    }

    static func url(_ kind: Kind, in domain: Domain) -> URL? { place(kind, in: domain)?.url }

    /// Whether a path is inside the current user's home folder.
    static func isInsideUserHome(_ path: String) -> Bool {
        guard let home = place(.home, in: .user) else { return false }
        return home.contains(path)
    }

    /// Whether a path is in the per-user scratch area macOS hands out under `/private/var/folders`.
    static func isPerUserTemporary(_ path: String) -> Bool {
        guard let place = place(.perUserTemporary, in: .system) else { return false }
        return place.contains(path)
    }

    // MARK: Containment

    /// Whether `path` is `prefix` or lies inside it, comparing whole path components.
    ///
    /// The component boundary is the entire point. `/Applications/Foo.app2` begins with the
    /// characters of `/Applications/Foo.app`, and a text prefix test would report one
    /// application's files as another's. Comparison is exact rather than case-folded: an APFS
    /// volume may be case-sensitive, `Foo.app` and `foo.app` can be two different bundles on
    /// one, and lowercasing everything to be safe on the volumes that are case-insensitive
    /// would be wrong on the volumes that are not.
    ///
    /// - Parameter prefix: A canonical path, with or without a trailing separator.
    static func contains(_ prefix: String, _ path: String) -> Bool {
        let root = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
        // The root of the filesystem contains everything below it, and has no component of
        // its own to compare.
        if root.isEmpty { return path.hasPrefix("/") }
        guard path.hasPrefix(root) else { return false }
        if path.count == root.count { return true }
        let boundary = path[path.index(path.startIndex, offsetBy: root.count)]
        return boundary == "/"
    }
}
