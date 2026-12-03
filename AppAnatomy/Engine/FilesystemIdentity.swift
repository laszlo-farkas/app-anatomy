import Darwin
import Foundation

// MARK: - Evidence vocabulary

extension EvidenceRecord.Kind {
    /// A path was resolved and the object it named was asked for its identity.
    ///
    /// The observation itself, not a resemblance. What it establishes is narrow and exact: at
    /// one moment, this name led to this object.
    static let filesystemIdentity: EvidenceRecord.Kind = "Filesystem identity of a path"
}

// MARK: - One observation

/// What a path was observed to name, and when.
///
/// The product already holds two pictures of the filesystem that never met. The runtime side —
/// open descriptors and memory mappings — identifies objects the way the kernel does, by device
/// and inode. The static side knows the bundle by path. Relating them by comparing path strings
/// is the one thing that must never happen: a path is a name, names are reused, and the same
/// name can lead to a different object a second later.
///
/// So the bridge is an observation, not a comparison. Something asks the filesystem what a name
/// leads to, right now, and records the answer with the moment it was taken. That answer is
/// evidence. Everything else in this file is built on it and may claim nothing more than it says.
struct FilesystemIdentityObservation: Sendable, Equatable {
    /// The three things the filesystem can tell us, kept apart because collapsing any two of
    /// them would turn a gap in knowledge into a statement about objects.
    enum Outcome: Sendable, Equatable {
        /// The name resolved, and this is the object it led to.
        case identified(FileObjectIdentity)
        /// The name resolved to nothing. An answer, not a gap: there is no object here.
        ///
        /// This also covers a file that vanished while it was being looked at. A single
        /// `stat` cannot tell "there was never anything here" from "it was removed a
        /// microsecond ago" — both arrive as `ENOENT`, and the kernel offers nothing that
        /// distinguishes them. The two are one case here because pretending otherwise would be
        /// inventing a fact. What it never means is "a different object": see
        /// `FilesystemCorrespondence`.
        case nameResolvedToNothing
        /// The question could not be answered, with the reason in the product's own vocabulary.
        case notEstablished(Absence)
    }

    /// The name that was asked about, as it was given.
    let path: String
    /// When the filesystem was asked. Not when the bundle was enumerated, not when any process
    /// was read: this observation and nothing else.
    let observedAt: Date
    let outcome: Outcome

    init(path: String, observedAt: Date, outcome: Outcome) {
        self.path = path
        self.observedAt = observedAt
        self.outcome = outcome
    }

    /// Why this observation says what it says, in the shared vocabulary.
    ///
    /// Derived rather than stored, and the reason is measured rather than stylistic. A bundle
    /// has thousands of paths and a reader asks about a handful: writing a sentence for every
    /// one of them cost more than the syscalls did. Visual Studio Code's 2 807 paths took
    /// 2.42 ms to observe and 4.84 ms to observe with a sentence built for each. The sentence is
    /// the same sentence, written when somebody wants to read it.
    var evidence: EvidenceRecord { Self.evidence(for: outcome, path: path) }

    /// The identity, where one was established. `nil` for both other outcomes, and a caller
    /// treating that `nil` as "a different object" would be making the mistake this file exists
    /// to prevent.
    var identity: FileObjectIdentity? {
        if case let .identified(identity) = outcome { return identity }
        return nil
    }

    /// The reason nothing was established, where that is what happened. `nil` when the name
    /// resolved — to an object or to nothing — because both of those are answers.
    var absence: Absence? {
        if case let .notEstablished(absence) = outcome { return absence }
        return nil
    }

    private static func evidence(for outcome: Outcome, path: String) -> EvidenceRecord {
        switch outcome {
        case let .identified(identity):
            EvidenceRecord(
                .filesystemIdentity, from: .openFiles,
                detail: "\"\(path)\" was resolved and named filesystem object \(identity). That is what the name led to when it was asked, and says nothing about what it led to before or leads to now.",
                value: identity.description, strength: .decisive, origin: .bundleContents)
        case .nameResolvedToNothing:
            EvidenceRecord(
                .filesystemIdentity, from: .openFiles,
                detail: "\"\(path)\" resolved to nothing when it was asked. Whether it never named anything or stopped naming it a moment earlier is not distinguishable, and neither reading makes any object a different object.",
                value: nil, strength: .decisive, polarity: .context, origin: .bundleContents)
        case let .notEstablished(absence):
            EvidenceRecord(
                .filesystemIdentity, from: .openFiles,
                detail: "The identity of \"\(path)\" was not established. \(absence.explanation)",
                value: nil, strength: .weak, polarity: .context, origin: .bundleContents)
        }
    }
}

// MARK: - Reading one

/// How a name is turned into an outcome.
///
/// A seam rather than an abstraction for its own sake. Every interesting case here — a denied
/// path, a name that resolves to nothing, an object replaced between two readings — is either
/// awkward or impossible to arrange on a real disk inside a test, and a model about the
/// difference between names and objects has to be testable on exactly those cases.
typealias FilesystemIdentityResolver = @Sendable (String) -> FilesystemIdentityObservation.Outcome

extension FilesystemIdentityObservation {
    /// Asks the filesystem what a name leads to.
    ///
    /// `stat`, which follows symbolic links, and the choice is not habit. The runtime side of
    /// this product never sees a link: a descriptor refers to the object a path resolved to, and
    /// the kernel reports that object. Measured on this Mac — a descriptor opened on `/etc`
    /// comes back from `libproc` carrying the device and inode of `/private/etc`, which is what
    /// `stat` returns and not what `lstat` returns. `lstat` would identify the link itself, an
    /// object no runtime observation in this product can ever be holding, and every
    /// correspondence built on it would fail for a reason that has nothing to do with the file.
    ///
    /// The `errno` vocabulary is read rather than lumped together, because "you may not look"
    /// and "there is nothing there" are different answers and a reader acting on them would act
    /// differently.
    static let filesystem: FilesystemIdentityResolver = { path in
        guard !path.isEmpty else {
            return .notEstablished(.notApplicable(because: "An empty string is not a path, so there is nothing to resolve."))
        }
        var status = stat()
        guard stat(path, &status) != 0 else {
            // `st_dev` is signed and the kernel's own `vst_dev` is not. The same bits either
            // way; the conversion is written out so nobody has to wonder whether it is a cast
            // or a reinterpretation. Verified against `libproc` on real files before this was
            // relied on.
            return .identified(FileObjectIdentity(deviceID: UInt32(bitPattern: status.st_dev),
                                                  inode: status.st_ino))
        }
        return switch errno {
        case ENOENT, ENOTDIR:
            .nameResolvedToNothing
        case EACCES, EPERM:
            // No remedy attached. A bundle path App Anatomy cannot resolve is unusual and the
            // fix is not reliably the reader's to make, so offering one would be a guess
            // dressed as a button.
            .notEstablished(.accessRestricted(because: "macOS would not let App Anatomy resolve this path."))
        case ELOOP:
            .notEstablished(.unknown(because: "The path loops through symbolic links and does not resolve to an object."))
        case ENAMETOOLONG:
            .notEstablished(.notApplicable(because: "The path is longer than the filesystem will accept, so it names nothing."))
        default:
            .notEstablished(.unreadable(because: "The filesystem refused the request with errno \(errno)."))
        }
    }

    /// Observes one path now.
    static func observe(_ path: String, at moment: Date,
                        using resolver: FilesystemIdentityResolver = Self.filesystem) -> Self {
        Self(path: path, observedAt: moment, outcome: resolver(path))
    }
}

// MARK: - Correspondence

/// Whether a statically known path and a runtime-observed object are the same filesystem object.
///
/// Three answers, and the distance between the second and the third is the whole point. Two
/// identified objects that differ really are different objects — that is a finding, and a
/// valuable one, because it is what a replaced-but-still-running binary looks like. An
/// observation that established nothing is *not* that. It is silence, and silence about an
/// object is not evidence against it.
enum FilesystemCorrespondence: Sendable, Equatable {
    /// Both were identified and the identities match.
    ///
    /// What this establishes, exactly and only: at `pathObservedAt`, the path named this object,
    /// and at `runtimeObservedAt`, a process was observed holding this object. It does not
    /// establish that the process loaded it, needs it, depends on it, read it, wrote it, owns
    /// it, or got it from that path; nor that the path named this object at any other moment,
    /// including now.
    case sameObject(FileObjectIdentity, pathObservedAt: Date, runtimeObservedAt: Date)
    /// Both were identified and the identities differ.
    ///
    /// The name and the object have come apart. A binary replaced on disk while the old one
    /// stays mapped looks exactly like this, and so does a name that has been given to something
    /// else entirely. Which of those happened is not established here.
    case differentObjects(atPath: FileObjectIdentity, observed: FileObjectIdentity,
                          pathObservedAt: Date, runtimeObservedAt: Date)
    /// Nothing was established about the path, so nothing follows about the object.
    case notEstablished(Absence)
    /// The path resolved to nothing, so there is no object of its to compare.
    ///
    /// Deliberately not `differentObjects`. An object that no name leads to is still the object
    /// the process is holding, and saying "different" here would be answering a question that
    /// was never asked.
    case noObjectAtPath

    var isSameObject: Bool {
        if case .sameObject = self { return true }
        return false
    }

    /// Whether the name and the object were both identified and came apart.
    var namesADifferentObject: Bool {
        if case .differentObjects = self { return true }
        return false
    }

    /// The short phrase a row shows, for the one case worth interrupting a reader about.
    ///
    /// Only the divergence gets a badge. A name that still leads where it was reported to lead
    /// is the ordinary case and labelling every such row would bury the one row that matters.
    /// Nothing else here is a badge either: a name that leads nowhere is already described by
    /// the deletion wording the reading has always had, and a question that was not asked has
    /// nothing to announce.
    var badge: String? {
        namesADifferentObject ? "Name leads elsewhere" : nil
    }

    /// The sentence shown beside the observed path, in the wording the whole model is held to.
    ///
    /// Observational throughout. It says what was resolved and when relative to the reading, and
    /// it does not say why the two differ: an update, a reinstall and a name given to something
    /// else all look identical from here, and picking one would be inventing a cause.
    var explanation: String {
        switch self {
        case .sameObject:
            "This name was resolved during the reading and led to the same filesystem object as the one observed here."
        case let .differentObjects(atPath, observed, _, _):
            "This name was resolved during the reading and led to filesystem object \(atPath), while the object observed here is \(observed). They are two objects. Why the name leads somewhere else is not established by this."
        case .noObjectAtPath:
            "This name was resolved during the reading and led to nothing. That leaves the object observed here neither confirmed as one the bundle carries nor ruled out."
        case let .notEstablished(absence):
            "What this name leads to was not established. \(absence.explanation)"
        }
    }
}

// MARK: - Asking the question

extension FilesystemIdentityObservation {
    /// What this observation of a name says about an object a process was seen holding.
    ///
    /// The whole comparison, and it is two integers against two integers. No path is compared
    /// with any path here: the path chose *which* observation to consult, and the observation is
    /// what decides.
    func correspondence(with identity: FileObjectIdentity,
                        runtimeObservedAt: Date) -> FilesystemCorrespondence {
        switch outcome {
        case let .identified(named):
            named == identity
                ? .sameObject(identity, pathObservedAt: observedAt,
                              runtimeObservedAt: runtimeObservedAt)
                : .differentObjects(atPath: named, observed: identity,
                                    pathObservedAt: observedAt,
                                    runtimeObservedAt: runtimeObservedAt)
        case .nameResolvedToNothing:
            .noObjectAtPath
        case let .notEstablished(absence):
            .notEstablished(absence)
        }
    }

    /// Asks the filesystem about the bundle names the kernel reported, and about nothing else.
    ///
    /// The narrowest surface that answers the question. Every other location a runtime object
    /// can be in — Caches, Preferences, a container — is classified by where its path *is*, and
    /// that claim is true as stated and needs no filesystem call. Only the bundle case ever went
    /// further and said the object is one the application ships, so only the bundle case has to
    /// be checked. Measured on five applications: tens of paths per reading rather than the
    /// hundreds or thousands a whole-bundle walk would take.
    ///
    /// One path per object, because the question is about the name the kernel gave us. An object
    /// reached under some other name the kernel did not report is not confirmed and not denied;
    /// it is simply not asked about, and `nil` says so.
    static func observingBundleNames(
        of paths: [FileObjectIdentity: [String]], bundlePrefix: String?,
        clock: () -> Date = { Date() },
        using resolver: FilesystemIdentityResolver = Self.filesystem
    ) -> [FileObjectIdentity: Self] {
        guard let bundlePrefix else { return [:] }
        var observations: [FileObjectIdentity: Self] = [:]
        for (object, names) in paths {
            guard let name = names.first(where: { StandardLocation.contains(bundlePrefix, $0) })
            else { continue }
            observations[object] = Self(path: name, observedAt: clock(), outcome: resolver(name))
        }
        return observations
    }
}
