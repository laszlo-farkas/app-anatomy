import Foundation

/// What this inspector can find out about an application's open files, what it cannot, and why.
///
/// Not a feature list. The question it answers is the one a reader has after seeing a blank
/// where they expected something: *is this missing because there was nothing, because macOS will
/// not say, or because App Anatomy does not do it yet?* Those are three different answers and
/// only one of them is anybody's to fix.
///
/// The distinction it exists to protect is between a *capability* and a *determination*. "Access
/// mode inspection is supported" and "this descriptor's access mode is unavailable" are both
/// true at once: the first is about the inspector, the second about one observation. Nothing
/// here is derived from a snapshot's contents except the counts that are explicitly observed.
///
/// Deliberately concrete and deliberately one inspector's. There is no protocol, no shared
/// matrix and no generic parameter: if a second inspector ever wants the same idea, that is when
/// there is evidence for what the shared shape should be.
struct OpenFileCapability: Sendable, Equatable {
    /// What App Anatomy does about one kind of observation.
    ///
    /// Its cases are the ones `Absence` already draws, because these are the same distinctions
    /// and a second vocabulary for them would be the thing the shared model exists to prevent.
    /// `supported` is the one case an absence has no word for, because an absence is never the
    /// answer when something works.
    enum State: Sendable, Equatable, Hashable {
        /// Observed, and reported.
        case supported
        /// Observed, but what it means rests on something undocumented, so the readings carry
        /// less than full confidence. Still an answer; just not a guaranteed one.
        case supportedWithCaveat
        /// macOS offers a supported way and App Anatomy does not use it yet. Nobody's platform
        /// limit — an honest admission, and the case most often mislabelled `unavailable`.
        case notImplemented
        /// The platform publishes no supported way to know. Nothing anybody can do.
        case unavailable
        /// Nothing is watching, so nothing follows from the silence in either direction.
        case notMonitored
        /// Another inspector owns it.
        case availableElsewhere(InspectionDestination)

        /// The word shown and written down. Matches `Absence.Reason` wherever the idea is the
        /// same, so one concept never reaches a reader under two names.
        var label: String {
            switch self {
            case .supported: "Supported"
            case .supportedWithCaveat: "Supported"
            case .notImplemented: Absence.Reason.notImplemented.rawValue
            case .unavailable: Absence.Reason.unavailable.rawValue
            case .notMonitored: Absence.Reason.notMonitored.rawValue
            case let .availableElsewhere(destination): "In \(destination.title)"
            }
        }

        /// The stable key for a document, which is not the label. A renamed heading must not
        /// change what a script reads.
        var key: String {
            switch self {
            case .supported: "supported"
            case .supportedWithCaveat: "supportedWithCaveat"
            case .notImplemented: "notImplemented"
            case .unavailable: "unavailable"
            case .notMonitored: "notMonitored"
            case .availableElsewhere: "availableElsewhere"
            }
        }

        var symbol: String {
            switch self {
            case .supported: "checkmark.circle"
            case .supportedWithCaveat: "checkmark.circle.badge.questionmark"
            case .notImplemented: Absence.Reason.notImplemented.symbol
            case .unavailable: Absence.Reason.unavailable.symbol
            case .notMonitored: Absence.Reason.notMonitored.symbol
            case .availableElsewhere: Absence.Reason.availableElsewhere.symbol
            }
        }

        /// Whether this is something a reader is getting answers about.
        var isObserved: Bool {
            self == .supported || self == .supportedWithCaveat
        }

        var destination: InspectionDestination? {
            guard case let .availableElsewhere(destination) = self else { return nil }
            return destination
        }
    }

    /// One thing this inspector either observes or does not.
    struct Feature: Identifiable, Sendable, Equatable {
        /// The stable identifier a document and a script use. Never derived from the label.
        let key: String
        /// What it is called where somebody reads it.
        let name: String
        let state: State
        /// Why it is in that state, always. A capability with nothing behind it would be the
        /// bare assertion the rest of this engine refuses to make, so there is no way to build
        /// one — the initialiser requires it and the tests hold that.
        let explanation: String
        /// An observed number, where the feature has one. The socket count is the example: it
        /// turns "another inspector handles those" from a gesture into a statement with a size.
        let observedCount: Int?

        init(key: String, name: String, state: State, explanation: String,
             observedCount: Int? = nil) {
            self.key = key
            self.name = name
            self.state = state
            self.explanation = explanation
            self.observedCount = observedCount
        }

        var id: String { key }
        var destination: InspectionDestination? { state.destination }
    }

    let features: [Feature]

    subscript(key: String) -> Feature? { features.first { $0.key == key } }

    /// What is being answered, and what is not, for one snapshot.
    ///
    /// Only the counts come from the snapshot. Every state is a fact about the inspector and is
    /// the same whichever application is being looked at — which is the point: a reader must not
    /// have to infer from an empty list whether something is unobserved or merely absent today.
    /// The report for a descriptor reading taken beside a memory-mapping reading.
    ///
    /// The mapping count is passed in rather than inferred, because a report that guessed at it
    /// would be claiming an observation nobody made.
    static func report(for snapshot: OpenFileSnapshot,
                       mappings: MemoryMappingSnapshot?) -> OpenFileCapability {
        let base = report(for: snapshot)
        guard let mappings else { return base }
        return OpenFileCapability(features: base.features.map { feature in
            guard feature.key == "memoryMappedFiles" else { return feature }
            return Feature(
                key: feature.key, name: feature.name,
                state: .supportedWithCaveat,
                explanation: "Every file-backed region of each process is read with PROC_PIDREGIONPATHINFO, and the filesystem object behind it is identified by the same device and inode the descriptor table reports — so an object seen both ways is recognised as one object. A mapping says the file is in the process's address space; it does not say the process read it, wrote it or needs it. Regions with no file behind them are counted and not listed, and a region carrying a path but no filesystem identity is counted rather than turned into an object.",
                observedCount: mappings.objectCount)
        })
    }

    static func report(for snapshot: OpenFileSnapshot) -> OpenFileCapability {
        OpenFileCapability(features: [
            Feature(
                key: "descriptorBackedFiles", name: "Open Files",
                state: .supported,
                explanation: "Every filesystem object a process holds a descriptor on is read from the kernel's own descriptor table, per process, with no shell tool and nothing injected into the application.",
                observedCount: snapshot.objectCount),
            Feature(
                key: "perProcessInspection", name: "Per-Process Inspection",
                state: .supported,
                explanation: "Each process is asked separately, so one that macOS will not let this user read costs only its own answer. Coverage says how many of them were reached.",
                observedCount: snapshot.coverage.inspectedProcessCount),
            Feature(
                key: "resolvedPath", name: "File Path",
                state: .supported,
                explanation: "The kernel names the object each descriptor refers to, and that name is reported as it came."),
            Feature(
                key: "accessMode", name: "Access Mode",
                state: .supportedWithCaveat,
                explanation: "Whether a descriptor was opened for reading, writing or both is read from its flags. The kernel stores that as its own read and write bits rather than as the constants open(2) takes, and that encoding is long-standing but is not published as an interface contract — so each reading is reported as likely rather than as certain. It says how the descriptor was opened, never that anything was read or written through it."),
            Feature(
                key: "deletedButOpen", name: "Deleted but Open",
                state: .supported,
                explanation: "An object whose last directory entry has been removed while a process still holds it open is recognised from the kernel's link count, not by asking the filesystem whether the path still resolves."),
            Feature(
                key: "filesystemObjectIdentity", name: "Filesystem Object Identity",
                state: .supported,
                explanation: "Objects are identified by device and inode, so one file reached through two names is one file and two different files reported at one name stay two."),
            Feature(
                key: "networkSockets", name: "Network Sockets",
                state: .availableElsewhere(.network),
                explanation: "Socket descriptors are counted here and described by the Network Inspector, which reads the socket table the same way this reads the descriptor table.",
                observedCount: snapshot.socketDescriptorCount),
            Feature(
                key: "memoryMappedFiles", name: "Memory-Mapped Files",
                state: .notImplemented,
                explanation: "A file mapped into memory whose descriptor has since been closed is not in the descriptor table. macOS provides a supported way to inspect mapped regions, but App Anatomy does not include them in this inspector yet."),
            Feature(
                key: "originalSymlinkPath", name: "Original Path Opened",
                state: .unavailable,
                explanation: "A descriptor refers to the object a path resolved to, and the kernel reports that object's name. The string the process passed to open() is recorded nowhere, so a path reached through a symbolic link is reported as its target and the original is not recoverable."),
            Feature(
                key: "historicalActivity", name: "Earlier File Use",
                state: .notMonitored,
                explanation: "This is a reading of what was open when each process was asked. A file opened and closed between two readings is never seen, and nothing here says what the application used before."),
            Feature(
                key: "readWriteActivity", name: "Reading and Writing",
                state: .notMonitored,
                explanation: "Whether data actually moved through a descriptor is not observed. An access mode is what the process asked for when it opened the object, which is a different thing from what it then did with it."),
        ])
    }

    /// The features worth telling a reader about up front: the ones that are *not* being
    /// answered here. Ordered as declared, so the pane and the document agree.
    ///
    /// A feature that points at another inspector is left out when nothing was observed for it.
    /// "Sockets are handled by the Network Inspector" is useful beside a count of 146 and is
    /// noise beside a count of zero — it would send somebody to a pane that has nothing for
    /// them. The feature stays in `features`, where a document records the boundary either way.
    var unobserved: [Feature] {
        features.filter { feature in
            guard feature.state.isObserved == false else { return false }
            if feature.state.destination != nil { return (feature.observedCount ?? 0) > 0 }
            return true
        }
    }
}
