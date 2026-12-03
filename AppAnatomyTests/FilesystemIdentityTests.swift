import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import AppAnatomy
#endif

/// What a path may and may not be allowed to say about a filesystem object.
///
/// Every test here is about one confusion: a path is a name observed at a time, and an object is
/// a thing the kernel identifies by device and inode. The two are related only by an observation,
/// never by comparing strings, and an observation that failed is not evidence of difference.
final class FilesystemIdentityTests: XCTestCase {
    private let earlier = Date(timeIntervalSince1970: 1_700_000_000)
    private let later = Date(timeIntervalSince1970: 1_700_000_060)

    private func object(_ device: UInt32, _ inode: UInt64) -> FileObjectIdentity {
        FileObjectIdentity(deviceID: device, inode: inode)
    }

    /// A stand-in filesystem: paths to outcomes, with anything unlisted resolving to nothing.
    private func resolver(_ table: [String: FilesystemIdentityObservation.Outcome])
        -> FilesystemIdentityResolver {
        { path in table[path] ?? .nameResolvedToNothing }
    }

    /// One observation of one name, taken at `earlier`.
    private func observe(_ path: String,
                         _ table: [String: FilesystemIdentityObservation.Outcome] = [:])
        -> FilesystemIdentityObservation {
        FilesystemIdentityObservation(path: path, observedAt: earlier, outcome: resolver(table)(path))
    }

    /// What one observed name says about one object a process was seen holding.
    private func correspondence(_ path: String,
                                _ table: [String: FilesystemIdentityObservation.Outcome],
                                holding identity: FileObjectIdentity) -> FilesystemCorrespondence {
        observe(path, table).correspondence(with: identity, runtimeObservedAt: later)
    }

    // MARK: Identity is what corresponds

    func testANameThatLeadsToTheObservedObjectIsTheSameObject() {
        let shipped = object(1, 100)
        let result = correspondence("/App.app/Contents/MacOS/App",
                                    ["/App.app/Contents/MacOS/App": .identified(shipped)],
                                    holding: shipped)
        guard case let .sameObject(identity, pathObservedAt, runtimeObservedAt) = result else {
            return XCTFail("The same identity on both sides is the same object.")
        }
        XCTAssertEqual(identity, shipped)
        XCTAssertEqual(pathObservedAt, earlier, "The name was resolved when it was resolved.")
        XCTAssertEqual(runtimeObservedAt, later, "And the process when the process was read.")
    }

    /// The case that makes the whole step worth doing, and it is not hypothetical: measured on
    /// this Mac, Google Chrome was running inode 163669220 from its main executable path while
    /// that path had come to name inode 167931870 after an update. Path matching calls that the
    /// bundle's executable. It is not.
    func testAPathThatLeadsToADifferentObjectDoesNotCorrespond() {
        let onDiskNow = object(1, 167_931_870)
        let stillRunning = object(1, 163_669_220)
        let result = correspondence("/Chrome.app/Contents/MacOS/Chrome",
                                    ["/Chrome.app/Contents/MacOS/Chrome": .identified(onDiskNow)],
                                    holding: stillRunning)
        guard case let .differentObjects(atPath, observed, _, _) = result else {
            return XCTFail("Both sides were identified and they differ. That is a finding, not a gap.")
        }
        XCTAssertEqual(atPath, onDiskNow)
        XCTAssertEqual(observed, stillRunning)
        XCTAssertFalse(result.isSameObject)
        XCTAssertTrue(result.namesADifferentObject)
    }

    /// Device is half the identity. Two filesystems number their inodes independently, and this
    /// is not academic: Safari's bundle directory sits on device 16777233 while the files inside
    /// it are on 16777234, because the bundle is a symlink into a mounted cryptex.
    func testTheDeviceParticipatesInIdentityNotTheInodeAlone() {
        let onOneVolume = object(16_777_233, 368_308)
        let onAnother = object(16_777_234, 368_308)
        let result = correspondence("/App.app/Contents/MacOS/App",
                                    ["/App.app/Contents/MacOS/App": .identified(onOneVolume)],
                                    holding: onAnother)
        XCTAssertFalse(result.isSameObject, "Same inode number, different filesystem, different object.")
        XCTAssertTrue(result.namesADifferentObject)
    }

    // MARK: Silence is not difference

    func testAPathThatCouldNotBeReadIsNotEvidenceOfADifferentObject() {
        let held = object(1, 100)
        let result = correspondence(
            "/App.app/Contents/MacOS/App",
            ["/App.app/Contents/MacOS/App":
                .notEstablished(.accessRestricted(because: "macOS would not let App Anatomy resolve this path."))],
            holding: held)
        guard case let .notEstablished(absence) = result else {
            return XCTFail("A denial establishes nothing about the object, in either direction.")
        }
        XCTAssertEqual(absence.reason, .accessRestricted)
        XCTAssertFalse(result.namesADifferentObject)
    }

    func testAPathThatNamesNothingIsNotADifferentObject() {
        let result = correspondence("/App.app/Contents/MacOS/Gone", [:], holding: object(1, 100))
        XCTAssertEqual(result, .noObjectAtPath,
                       "An object no name leads to is still the object the process is holding.")
        XCTAssertFalse(result.namesADifferentObject)
    }

    /// The deleted-but-open case: the kernel still remembers a name for an object whose last
    /// directory entry is gone. That name must not be turned back into identity, and it must not
    /// be turned into a denial either.
    func testTheRememberedNameOfADeletedObjectNeitherConfirmsNorDenies() {
        let stillHeld = object(1, 100)
        let result = correspondence("/App.app/Contents/Resources/removed.db", [:], holding: stillHeld)
        XCTAssertEqual(result, .noObjectAtPath)
        XCTAssertFalse(result.isSameObject)
        XCTAssertFalse(result.namesADifferentObject)
        XCTAssertNil(result.badge, "There is nothing to announce about a name that leads nowhere.")
    }

    // MARK: The observation itself

    func testAnIdentityIsNeverBuiltFromAPathString() {
        // Two names whose text is as alike as text gets, leading to two objects.
        let table: [String: FilesystemIdentityObservation.Outcome] = [
            "/App.app/Contents/MacOS/App": .identified(object(1, 100)),
            "/App.app/Contents/MacOS/App ": .identified(object(1, 101)),
        ]
        XCTAssertNotEqual(observe("/App.app/Contents/MacOS/App", table).identity,
                          observe("/App.app/Contents/MacOS/App ", table).identity)

        // And one object under two textually unrelated names: correspondence follows identity.
        let shared = object(2, 200)
        let links: [String: FilesystemIdentityObservation.Outcome] = [
            "/App.app/Contents/MacOS/App": .identified(shared),
            "/completely/elsewhere/x": .identified(shared),
        ]
        XCTAssertTrue(correspondence("/App.app/Contents/MacOS/App", links, holding: shared).isSameObject)
        XCTAssertTrue(correspondence("/completely/elsewhere/x", links, holding: shared).isSameObject)
    }

    func testEveryObservationCarriesWhenItWasTaken() {
        XCTAssertEqual(observe("/a", ["/a": .identified(object(1, 1))]).observedAt, earlier)
    }

    func testEveryObservationCarriesItsEvidence() {
        let evidence = observe("/App.app/Contents/MacOS/App",
                               ["/App.app/Contents/MacOS/App": .identified(object(1, 100))]).evidence
        XCTAssertEqual(evidence.kind, .filesystemIdentity)
        XCTAssertEqual(evidence.value, "1:100")
        XCTAssertEqual(evidence.strength, .decisive)
    }

    // MARK: Only bundle names are asked about

    /// The observation surface is the narrow one: names inside the bundle, because those are the
    /// only ones whose classification ever claimed more than location.
    func testOnlyNamesInsideTheBundleAreObserved() {
        let inside = object(1, 1), outside = object(1, 2), unnamed = object(1, 3)
        let observations = FilesystemIdentityObservation.observingBundleNames(
            of: [inside: ["/App.app/Contents/MacOS/App"],
                 outside: ["/Users/someone/Library/Caches/thing.db"],
                 unnamed: []],
            bundlePrefix: "/App.app/",
            clock: { self.earlier },
            using: resolver(["/App.app/Contents/MacOS/App": .identified(inside)]))
        XCTAssertEqual(Set(observations.keys), [inside],
                       "A cache file's location claim is true as stated and needs no syscall.")
        XCTAssertNil(observations[outside])
        XCTAssertNil(observations[unnamed])
    }

    func testNoBundleMeansNoObservationsAtAll() {
        let held = object(1, 1)
        XCTAssertTrue(FilesystemIdentityObservation.observingBundleNames(
            of: [held: ["/App.app/Contents/MacOS/App"]], bundlePrefix: nil,
            clock: { self.earlier }, using: resolver([:])).isEmpty)
    }

    // MARK: Nothing beyond sameness is claimed

    /// The wording is the feature. Every sentence this model *authors* was read, and none of
    /// them says the process did anything with the object.
    ///
    /// Scoped to the authored sentences on purpose. The restricted case ends by quoting the
    /// shared `Absence` vocabulary, whose framing is "App Anatomy is not permitted to read
    /// this" — a denial of reading, not a claim of it. A scan that cannot tell a negation from
    /// an assertion would reject the product's own disclaimers, so the quoted part is asserted
    /// separately below rather than swept.
    func testNoAuthoredSentenceClaimsActivityDependencyOrOwnership() {
        let forbidden = [" read ", " wrote ", " loaded ", " requires ", " depends ", " owns ",
                         " caused ", " originated ", " currently ", " always ", " still names "]
        let held = object(1, 100)
        var sentences = [observe("/found", ["/found": .identified(held)]).evidence.detail,
                         observe("/gone").evidence.detail]
        sentences += [correspondence("/found", ["/found": .identified(held)], holding: held).explanation,
                      correspondence("/found", ["/found": .identified(object(1, 999))], holding: held).explanation,
                      correspondence("/gone", [:], holding: held).explanation]
        for sentence in sentences {
            let authored = " \(sentence.lowercased()) "
            for word in forbidden {
                XCTAssertFalse(authored.contains(word),
                               "\"\(word.trimmingCharacters(in: .whitespaces))\" appears in: \(sentence)")
            }
        }
    }

    /// And the quoted part really is the shared vocabulary, not a second one invented here.
    func testTheRestrictedCaseDefersToTheSharedAbsenceWording() throws {
        let observation = observe("/denied",
                                  ["/denied": .notEstablished(.accessRestricted(because: "macOS refused."))])
        let absence = try XCTUnwrap(observation.absence)
        XCTAssertTrue(observation.evidence.detail.hasSuffix(absence.explanation),
                      "The reason is quoted from Absence rather than restated in this file's words.")
        XCTAssertEqual(observation.evidence.polarity, .context,
                       "A failure to establish argues for nothing and against nothing.")
    }

    /// The divergence is stated without saying why it happened. An update, a reinstall and a
    /// name given to something else all look the same from here.
    func testTheDivergenceIsStatedWithoutACause() {
        let explanation = correspondence("/App.app/Contents/MacOS/App",
                                         ["/App.app/Contents/MacOS/App": .identified(object(1, 1))],
                                         holding: object(1, 2)).explanation.lowercased()
        for word in ["outdated", "stale", "old version", "replaced", "orphan", "leftover",
                     "suspicious", "modified", "tampered", "update"] {
            XCTAssertFalse(explanation.contains(word), "\"\(word)\" is a cause, and no cause was observed.")
        }
        XCTAssertTrue(explanation.contains("not established"))
    }

    func testCorrespondenceCarriesTwoTimesAndNoSpanBetweenThem() {
        let shipped = object(1, 100)
        let result = correspondence("/App.app/Contents/MacOS/App",
                                    ["/App.app/Contents/MacOS/App": .identified(shipped)],
                                    holding: shipped)
        let fields = Mirror(reflecting: result).children.compactMap(\.label)
        XCTAssertFalse(fields.contains("isActive"))
        XCTAssertFalse(fields.contains("firstSeen"))
        XCTAssertFalse(fields.contains("lastSeen"))
        guard case let .sameObject(_, pathObservedAt, runtimeObservedAt) = result else {
            return XCTFail("Expected a correspondence.")
        }
        XCTAssertNotEqual(pathObservedAt, runtimeObservedAt,
                          "Two observations at two moments, and the model says so rather than picking one.")
    }

    // MARK: The real filesystem, on cases this Mac actually has

    /// `stat` and not `lstat`, proven rather than asserted: a descriptor opened on a symbolic
    /// link is reported by the kernel as the object the link leads to, so the static side has to
    /// resolve the same way or nothing will ever correspond.
    func testTheRealResolverFollowsSymbolicLinks() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("appanatomy-symlink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let target = root.appendingPathComponent("target")
        let link = root.appendingPathComponent("link")
        FileManager.default.createFile(atPath: target.path, contents: Data("x".utf8))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let viaTarget = FilesystemIdentityObservation.observe(target.path, at: Date())
        let viaLink = FilesystemIdentityObservation.observe(link.path, at: Date())
        XCTAssertNotNil(viaTarget.identity)
        XCTAssertEqual(viaTarget.identity, viaLink.identity,
                       "The link and its target are one object here, which is what the kernel reports for a descriptor.")
    }

    func testTheRealResolverSeparatesNothingThereFromNotAllowed() {
        let missing = FilesystemIdentityObservation.observe(
            "/private/tmp/appanatomy-does-not-exist-\(UUID().uuidString)", at: Date())
        XCTAssertEqual(missing.outcome, .nameResolvedToNothing)
        XCTAssertNil(missing.absence, "Nothing there is an answer, not a failure to answer.")

        let empty = FilesystemIdentityObservation.observe("", at: Date())
        XCTAssertEqual(empty.absence?.reason, .notApplicable)
    }

    /// One object, two names, on the real filesystem rather than through the seam. Hard links
    /// are real in shipped bundles — measured: 3 in Safari, 4 in Chrome, 4 in Visual Studio
    /// Code, 10 in 1Password.
    func testTheRealResolverGivesOneIdentityToAHardLink() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("appanatomy-hardlink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let original = root.appendingPathComponent("original")
        let second = root.appendingPathComponent("second")
        FileManager.default.createFile(atPath: original.path, contents: Data("x".utf8))
        try FileManager.default.linkItem(at: original, to: second)

        let identity = try XCTUnwrap(FilesystemIdentityObservation.observe(original.path, at: Date()).identity)
        let viaSecond = FilesystemIdentityObservation.observe(second.path, at: Date())
        XCTAssertEqual(viaSecond.identity, identity)
        XCTAssertTrue(viaSecond.correspondence(with: identity, runtimeObservedAt: Date()).isSameObject,
                      "Either name leads to the one object, so either name confirms it.")
    }

    /// Replacement on the real filesystem: the name stays, the object behind it does not.
    func testTheRealResolverSeesAReplacedObjectAsADifferentObject() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("appanatomy-replace-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let path = root.appendingPathComponent("binary").path
        FileManager.default.createFile(atPath: path, contents: Data("old".utf8))
        let before = try XCTUnwrap(FilesystemIdentityObservation.observe(path, at: Date()).identity)

        try FileManager.default.removeItem(atPath: path)
        FileManager.default.createFile(atPath: path, contents: Data("new".utf8))

        let after = FilesystemIdentityObservation.observe(path, at: Date())
        XCTAssertNotEqual(after.identity, before, "One name, two objects, and the name is not the object.")
        XCTAssertTrue(after.correspondence(with: before, runtimeObservedAt: Date()).namesADifferentObject,
                      "A process still holding the old object must not be told it has the new one.")
    }
}
