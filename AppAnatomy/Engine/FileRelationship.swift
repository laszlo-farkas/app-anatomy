import Foundation

// MARK: - Relationship

/// Where an observed path is, and nothing about whose file it is.
///
/// The distinction this type exists to hold is the one the whole feature turns on. A process
/// having a file open is an observation about the process. Where that file sits is an
/// observation about the path. Neither of them, alone or together, says the file belongs to the
/// application — and the case that makes it obvious is the one to keep in mind while reading
/// every case below: Pages opening `~/Documents/contract.pages` tells you that Pages has it
/// open and that it is one of the person's own files. It does not make it Pages's file, and
/// nothing here will ever say it does.
///
/// So every case names a *location*. `applicationSupport` means the path is inside a standard
/// Application Support folder; it does not mean this application put it there, owns it, or would
/// leave it behind. Establishing that takes evidence this inspector does not have — a bundle
/// identifier in the path, a signature, a declaration — and is the Uninstall Analyzer's work,
/// not a conclusion to be reached by noticing where something is.
enum FileRelationship: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    /// The path the kernel reported is inside the bundle of the application being inspected.
    ///
    /// Containment and nothing else, like every other case here. It used to be documented as
    /// meaning "the file is part of what the application ships", and that was a real defect: a
    /// name inside the bundle does not establish that the object behind it is one the bundle
    /// carries. Measured on this Mac, Google Chrome was executing one filesystem object while
    /// its main executable path had come to name another.
    ///
    /// Whether the name still leads to the object is a separate question, answered by a separate
    /// observation — see `OpenFileRecord.bundleCorrespondence`. Judged by whole path components,
    /// so a neighbouring `Foo.app2` is not inside `Foo.app`.
    case insideApplicationBundle = "Application Bundle"
    /// Inside a standard Application Support folder. Says nothing about which application's.
    case applicationSupport = "Application Support"
    /// Inside a standard Preferences folder. Not a claim that the file is this app's defaults.
    case preferences = "Preferences"
    /// Inside a standard Caches folder. Not a claim that this application wrote it, and not a
    /// claim that it is safe to remove.
    case cache = "Cache"
    /// Inside `~/Library/Containers`, the sandbox store macOS gives an application.
    ///
    /// A container belongs to the application whose identifier names it, which is a stronger
    /// statement than this case makes — this one only says the path is in the containers folder.
    case container = "Container"
    /// Inside `~/Library/Group Containers`, which is shared between applications by design.
    case groupContainer = "Group Container"
    /// Inside a standard Logs folder.
    case logs = "Logs"
    /// Scratch space: `/tmp`, `/private/var/tmp`, or the per-user area under
    /// `/private/var/folders`. Contents are transient by design and belong to nobody for long.
    case temporary = "Temporary"
    /// In a library folder, in no more specific standard place inside it.
    ///
    /// Kept apart from `userFile` deliberately. `~/Library` is where applications keep their
    /// state, not where a person keeps their things, and folding it into "user file" would
    /// describe an application's own store as the person's own content.
    case library = "Library"
    /// Content the person controls, in their home folder and outside every application-managed
    /// location.
    ///
    /// Documents, Desktop and Downloads, but also `~/Projects`, `~/Pictures`, `~/Music` and
    /// anything else in the home folder that is not Library, not a container and not temporary.
    /// This is the case that must never become an ownership claim: an application holding one of
    /// these open has opened somebody's file, which is the most ordinary thing an application
    /// does and the least evidence of ownership there is.
    case userFile = "User File"
    /// Part of macOS: the system volume, the Unix directories Apple ships, device nodes and
    /// system databases. Shared by every process on the Mac and belonging to none of them.
    case systemResource = "System Resource"
    /// Software installed outside macOS's own directories — Homebrew, MacPorts, `/usr/local`.
    ///
    /// Not a system resource: Apple neither ships nor manages it. Not this application's either.
    /// It is a third party's, which is a real and separate answer.
    case localSoftware = "Local Software"
    /// Under `/Volumes`.
    ///
    /// Named for the mount point rather than for a kind of hardware, because that is all the
    /// path supports. What is mounted there may be an external disk, a disk image, a network
    /// share or a second internal volume, and the path does not say which.
    case mountedVolume = "Mounted Volume"
    /// A usable absolute path in none of the recognised locations. A real answer: the file was
    /// observed, and it is somewhere App Anatomy has no standard name for.
    case other = "Other"
    /// The path itself could not be used — empty, or not absolute. Distinct from `other`: there
    /// the location is known and unremarkable, here there is no location to speak of.
    case unknown = "Unknown"

    var symbol: String {
        switch self {
        case .insideApplicationBundle: "shippingbox"
        case .applicationSupport: "folder"
        case .preferences: "slider.horizontal.3"
        case .cache: "arrow.clockwise.circle"
        case .container, .groupContainer: "shippingbox.circle"
        case .logs: "doc.text"
        case .temporary: "clock.arrow.circlepath"
        case .library: "building.columns"
        case .userFile: "person.crop.square"
        case .systemResource: "gearshape"
        case .localSoftware: "wrench.and.screwdriver"
        case .mountedVolume: "externaldrive"
        case .other: "questionmark.folder"
        case .unknown: "questionmark.circle"
        }
    }

    /// What the case claims, in one sentence, and what it does not.
    ///
    /// Written here rather than in the interface so that two panes cannot describe one
    /// relationship differently, and so that the disclaimer cannot be dropped by whoever is
    /// short of space.
    var explanation: String {
        switch self {
        case .insideApplicationBundle:
            "The path is inside the bundle of the application being inspected. That is where the name is, not which object it leads to — a name inside a bundle can come to lead somewhere else."
        case .applicationSupport:
            "The path is inside a standard Application Support folder. That is where it is, not whose it is — the folder holds the data of every application that uses one."
        case .preferences:
            "The path is inside a standard Preferences folder. Which application's preferences these are is a separate question this does not answer."
        case .cache:
            "The path is inside a standard Caches folder. That says where the file is, not that this application wrote it or that removing it would be safe."
        case .container:
            "The path is inside the Containers folder, where macOS keeps the sandboxed store of an application. Which application's container it is is not established here."
        case .groupContainer:
            "The path is inside Group Containers, which exists so that several applications can share a store. Being here is if anything evidence against a single owner."
        case .logs:
            "The path is inside a standard Logs folder."
        case .temporary:
            "The path is in temporary space, which the system clears and which no application keeps."
        case .library:
            "The path is inside a Library folder but in none of its standard subfolders. Library is where applications keep their state, which is why it is not counted as the person's own content."
        case .userFile:
            "The path is in this person's home folder and outside every application-managed location, so it is their own content. An application having it open means it was opened — not that it belongs to the application."
        case .systemResource:
            "The path is part of macOS. Every process on the Mac uses these, and none of them owns one."
        case .localSoftware:
            "The path is in a location used by software installed outside macOS's own directories, such as Homebrew. Neither Apple's to manage nor this application's."
        case .mountedVolume:
            "The path is on a mounted volume. That may be an external disk, a disk image, a network share or another internal volume — the path does not say which."
        case .other:
            "The file was observed at an absolute path in none of the standard locations App Anatomy recognises."
        case .unknown:
            "The kernel reported something that cannot be read as a path, so where this file is was not established."
        }
    }

    /// Whether the case is about a place a person's own content lives.
    ///
    /// Exists so that no interface has to rediscover it, and so that the rule it guards — a
    /// user file is never evidence of application ownership — is written once. See
    /// `OpenFileRecord` for the invariant itself.
    var isUserContent: Bool { self == .userFile }
}

// MARK: - Classification

extension FileRelationship {
    /// Where an observed path is.
    ///
    /// Lexical, deterministic and free of filesystem work: the standard places were resolved
    /// once when `StandardLocation.all` was built, and the path handed in is already the one the
    /// kernel resolved the descriptor to. Nothing is stat-ed, nothing is resolved a second time,
    /// and the answer for a given path never changes between two calls.
    ///
    /// The bundle is checked first and the standard table second, most specific match winning.
    /// That ordering is what makes an application running from a disk image read as being inside
    /// its own bundle rather than as being on a mounted volume, and what keeps
    /// `~/Library/Containers/…` from being swallowed by `~/Library` or by the home folder.
    ///
    /// - Parameter bundlePrefix: The inspected application's canonical path with a trailing
    ///   separator, when there is one. Canonical because the descriptor paths are, and passed in
    ///   already resolved so that a snapshot resolves it once rather than once per file.
    static func of(_ path: String, bundlePrefix: String?) -> FileRelationship {
        guard path.hasPrefix("/") else { return .unknown }
        if let bundlePrefix, StandardLocation.contains(bundlePrefix, path) {
            return .insideApplicationBundle
        }
        // The root of the boot volume, which processes that watch the filesystem really do hold
        // open. Matched exactly rather than as a prefix: every absolute path is inside the root,
        // so a prefix entry for it would swallow `other` entirely and call the whole filesystem
        // a system resource.
        if path == "/" { return .systemResource }
        guard let place = StandardLocation.place(containing: path) else { return .other }
        return relationship(of: place)
    }

    /// The same, for a caller holding a bundle URL rather than a resolved prefix. Resolves the
    /// bundle path, so a caller with many paths should resolve once and use `bundlePrefix:`.
    static func of(_ path: String, applicationBundle: URL?) -> FileRelationship {
        of(path, bundlePrefix: applicationBundle?.canonicalPrefix)
    }

    /// How a standard place reads as a relationship.
    ///
    /// The file inspector's own mapping over shared path knowledge. The uninstall scan maps the
    /// same places onto its own categories, and the two deliberately disagree: a launch agent is
    /// a leftover worth naming when removing an application, and merely a file in a Library
    /// folder when asking where an open descriptor points.
    private static func relationship(of place: StandardLocation.Place) -> FileRelationship {
        switch place.kind {
        case .applicationSupport: .applicationSupport
        case .caches: .cache
        case .preferences, .preferencesByHost: .preferences
        case .containers: .container
        case .groupContainers: .groupContainer
        case .logs: .logs
        case .temporary, .perUserTemporary: .temporary
        case .savedApplicationState, .httpStorage, .webKitStorage, .launchAgents,
             .launchDaemons, .privilegedHelperTools, .library:
            .library
        case .systemVolume, .unixSystem, .devices, .systemDatabase: .systemResource
        case .localSoftware: .localSoftware
        case .volumes: .mountedVolume
        // An application bundle that is not the one being inspected is another application's
        // code, which is not this application's file and not a system resource either.
        case .applications: .other
        // The home folder itself, reached only when nothing inside it matched.
        case .home: .userFile
        }
    }
}

// MARK: - Observed path

/// One path a filesystem object was observed at, and where that path is.
///
/// The relationship belongs here rather than on the object because one object can be observed at
/// more than one path, and those paths can be in different places. A hard link between
/// `~/Documents/notes.db` and `~/Library/Application Support/Example/notes.db` is one file with
/// two names, one of which is the person's content and one of which is in an application's
/// store — and collapsing that to a single answer would have to discard one of two true things.
struct ObservedFilePath: Identifiable, Sendable, Equatable {
    let path: String
    let relationship: FileRelationship
    /// Why the path was placed where it was. A claim about location, and the detail says so in
    /// as many words, so that a reader following the evidence back never finds this standing in
    /// for a claim about ownership.
    let evidence: EvidenceRecord

    init(path: String, bundlePrefix: String?) {
        self.path = path
        let relationship = FileRelationship.of(path, bundlePrefix: bundlePrefix)
        self.relationship = relationship
        evidence = Self.evidence(for: relationship, path: path)
    }

    var id: String { path }

    /// How firmly the *location* is established, which is all this is ever about.
    ///
    /// Derived from the evidence like every other confidence in the engine, never written down.
    /// It is `nil` for a path that could not be read as a path, because there is then nothing
    /// arguing for any location at all.
    var confidence: Confidence? { Confidence(evidence: [evidence]) }

    var name: String { (path as NSString).lastPathComponent }

    private static func evidence(for relationship: FileRelationship,
                                 path: String) -> EvidenceRecord {
        switch relationship {
        case .unknown:
            // Nothing supports a location, so nothing here argues for one. Context rather than
            // support, which is what leaves `confidence` empty instead of manufacturing a level.
            EvidenceRecord(
                .fileLocation, from: .openFiles,
                detail: "macOS reported \"\(path)\" for this descriptor, which is not an absolute path. Where the file is was not established, and nothing is assumed in place of it.",
                value: path, strength: .weak, polarity: .context, origin: .kernel)
        case .other:
            EvidenceRecord(
                .fileLocation, from: .openFiles,
                detail: "The path lies in none of the standard macOS locations App Anatomy recognises. That is a fact about where it is and says nothing about whose it is.",
                value: path, strength: .decisive, polarity: .supports, origin: .location)
        default:
            // Containment is arithmetic on the path against places resolved once. There is
            // nothing uncertain in it — and nothing about ownership in it either, which the
            // relationship's own explanation is carried here to keep saying.
            EvidenceRecord(
                .fileLocation, from: .openFiles,
                detail: "\(relationship.explanation) This is a reading of where the path is, not of who the file belongs to.",
                value: path, strength: .decisive, polarity: .supports, origin: .location)
        }
    }
}

extension EvidenceRecord.Kind {
    /// Where an observed path sits among the standard places on this Mac.
    static let fileLocation: EvidenceRecord.Kind = "Filesystem location"
}
