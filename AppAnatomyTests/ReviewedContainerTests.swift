import Foundation
import XCTest
@testable import AnatomyCore

final class ReviewedContainerTests: XCTestCase {
    func testSnapshotRequiresExactDigestAndRefusesSymbolicLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.pkg")
        let bytes = Data("xar!sample".utf8)
        try bytes.write(to: source)
        let digest = try BundleContentHash.file(at: source).hex
        let destination = root.appendingPathComponent("copy.pkg")
        try ReviewedContainerSnapshot.copy(source, expectedSHA256: digest, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertThrowsError(try ReviewedContainerSnapshot.copy(source, expectedSHA256: digest, to: destination))
        let link = root.appendingPathComponent("link.pkg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try ReviewedContainerSnapshot.copy(link, expectedSHA256: digest, to: root.appendingPathComponent("link-copy")))
        try Data("changed".utf8).write(to: source)
        XCTAssertThrowsError(try ReviewedContainerSnapshot.copy(source, expectedSHA256: digest, to: root.appendingPathComponent("changed"))) {
            XCTAssertEqual($0 as? ReviewedContainerSnapshot.Failure, .changed)
        }
    }

    func testOnlyExactOwnedDMGCanBeDetached() throws {
        let image = URL(fileURLWithPath: "/private/tmp/owned/reviewed.dmg")
        func plist(_ rows: [[String: Any]]) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: ["images": rows], format: .xml, options: 0)
        }
        let owned: [String: Any] = ["image-path": image.path, "system-entities": [["dev-entry": "/dev/disk17"],["dev-entry": "/dev/disk17s1"]]]
        let other: [String: Any] = ["image-path": image.path + ".other", "system-entities": [["dev-entry": "/dev/disk4"]]]
        XCTAssertEqual(try DownloadedDMGInspection.ownedDevices(in: plist([other, owned]), image: image), ["/dev/disk17"])
        XCTAssertTrue(try DownloadedDMGInspection.ownedDevices(in: plist([other]), image: image).isEmpty)
        XCTAssertThrowsError(try DownloadedDMGInspection.ownedDevices(in: plist([owned, owned]), image: image))
    }

    func testMountOutsidePrivateRootIsRejected() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["system-entities": [["mount-point": "/Volumes/Unrelated"]]], format: .xml, options: 0)
        XCTAssertThrowsError(try DownloadedDMGInspection.mountedRoots(in: data, mountRoot: URL(fileURLWithPath: "/private/tmp/owned")))
    }

    func testPKGSandboxRejectsNonPrivatePaths() throws {
        let box = URL(fileURLWithPath: "/private/tmp/AppAnatomy-pkg-" + UUID().uuidString)
        let work = box.appendingPathComponent("work")
        let valid = try DownloadedPKGInspection.profile(box: box, work: work)
        XCTAssertTrue(valid.contains("(deny network*)"))
        XCTAssertTrue(valid.contains("(deny process-exec)"))
        XCTAssertTrue(valid.contains("(deny file-write*"))
        XCTAssertThrowsError(try DownloadedPKGInspection.profile(box: box, work: URL(fileURLWithPath: "/Users")))
        XCTAssertThrowsError(try DownloadedPKGInspection.profile(box: URL(fileURLWithPath: "/Volumes/Work"), work: work))
    }
}

extension ReviewedContainerTests {
    func testSignaturePreflightRejectsTraversalInExecutableAndResourceSeal() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = temp.appendingPathComponent("Example.app")
        let contents = app.appendingPathComponent("Contents")
        let sig = contents.appendingPathComponent("_CodeSignature")
        try FileManager.default.createDirectory(at: sig, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let info = contents.appendingPathComponent("Info.plist")
        let resources = sig.appendingPathComponent("CodeResources")
        func write(_ value: [String: Any], to path: URL) throws {
            try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: path)
        }
        try write(["CFBundleExecutable":"Example Tool"], to: info)
        try write(["files2":["Resources/example.txt": Data([1])]], to: resources)
        try ContainedBundleTreeValidator.validateSignatureInputs(at: app, plan: ContainedBundleTreeValidator.plan(at: app))
        try write(["CFBundleExecutable":"../../outside"], to: info)
        XCTAssertThrowsError(try ContainedBundleTreeValidator.validateSignatureInputs(at: app, plan: ContainedBundleTreeValidator.plan(at: app)))
        try write(["CFBundleExecutable":"Example Tool"], to: info)
        try write(["files2":["../../outside": Data([1])]], to: resources)
        XCTAssertThrowsError(try ContainedBundleTreeValidator.validateSignatureInputs(at: app, plan: ContainedBundleTreeValidator.plan(at: app)))
    }
}

extension ReviewedContainerTests {
    func testZIPMetadataReconstructionChecksDigestModesAndUnexpectedPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Example.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let binary = app.appendingPathComponent("example")
        try Data("abcd".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let plan = try ContainedBundleTreeValidator.plan(at: app)
        let name = "Example.app/example"
        let receipt = ArchiveZIPPayload.Receipt(path: name, byteCount: 4, sha256: try BundleContentHash.file(at: binary).hex)
        func validate() throws {
            try DownloadedZIPMetadataInspection.validateMaterializedBundle(app: app, memberPath: "Example.app", extractedRoot: root, expected: plan.entries, receipts: [name:receipt], modes: [name:0o100700], links: [:])
        }
        try validate()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: binary.path)
        XCTAssertThrowsError(try validate())
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        try Data("wxyz".utf8).write(to: binary)
        XCTAssertThrowsError(try validate())
        try Data("abcd".utf8).write(to: binary)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("unexpected"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try validate())
    }
}

extension ReviewedContainerTests {
    func testDownloadedContentsNeverRetainFileURLs() throws {
        let root = URL(fileURLWithPath: "/private/tmp/Example.app")
        let child = AnatomyNode(id: "Contents/Info.plist", url: root.appendingPathComponent("Contents/Info.plist"), kind: .file, bytes: 42, architectures: [], children: nil)
        let node = AnatomyNode(id: ".", url: root, kind: .application, bytes: 42, architectures: [], children: [child])
        let report = AnatomyReport(root: node, metadata: nil, metadataIssue: root.path, modificationDate: nil, fileCount: 1, issues: [], inspectedAt: Date())
        let view = report.archivePresentation(memberPath: "Installer/Example.app")
        XCTAssertFalse(view.root.url.isFileURL)
        XCTAssertEqual(view.root.url.lastPathComponent, "Example.app")
        XCTAssertEqual(view.root.children?.first?.url.lastPathComponent, "Info.plist")
        XCTAssertFalse(try XCTUnwrap(view.root.children?.first).url.isFileURL)
        XCTAssertEqual(view.metadataIssue, "Installer/Example.app")
    }
}

extension ReviewedContainerTests {
    func testDownloadedPrivacyNeverReadsInstalledPermissionOrActivity() throws {
        for category in PrivacyCategory.allCases {
            let permission = DownloadedPrivacyPermissionProvider().permission(for: category,
                bundleIdentifier: "com.example.same-as-installed", now: Date())
            XCTAssertEqual(permission.state, .unavailable)
            XCTAssertTrue(permission.evidence.allSatisfy { $0.detail.contains("No installed-app permission") })
            XCTAssertEqual(UnmonitoredPrivacyActivityProvider().activity(for: category,
                bundleIdentifier: "com.example.same-as-installed").state, .notMonitored)
        }
    }
}

extension ReviewedContainerTests {
    func testDownloadedOverviewHasDistinctRuntimeAndIdentity() throws {
        let identity = AnatomyApplicationIdentity(name: "Same Name", bundleIdentifier: "com.example.same", version: "2.0", build: "3", path: "Installer/Same Name.app", bytes: 42)
        var builder = ApplicationOverviewBuilder(application: nil, downloadedIdentity: identity)
        // Even a mistaken caller marking runtime sampled may not turn a
        // download into an installed/running application's facts.
        builder.hasSampledRuntime = true
        let view = builder.build()
        XCTAssertEqual(view.identifier, "com.example.same")
        XCTAssertEqual(view.path, "Installer/Same Name.app")
        XCTAssertEqual(view.version, "2.0 (3)")
        let runtime = try XCTUnwrap(view.band(.rightNow))
        guard case .unavailable? = runtime.absence else { return XCTFail("Archive runtime must be unavailable") }
    }
}

extension ReviewedContainerTests {
    func testDownloadsInventoryOnlyListsImmediateRegularContainers() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["Alpha.dmg", "Beta.pkg", "Gamma.ZIP", "Other.txt"] {
            try Data("fixture".utf8).write(to: folder.appendingPathComponent(name))
        }
        let nested = folder.appendingPathComponent("folder.zip")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try Data().write(to: nested.appendingPathComponent("nested.dmg"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.pkg"), withDestinationURL: folder.appendingPathComponent("Beta.pkg"))
        let inventory = try DownloadedPackageInventory.read(folder: folder)
        XCTAssertEqual(inventory.entries.map(\.name), ["Alpha.dmg", "Beta.pkg", "Gamma.ZIP"])
        XCTAssertTrue(inventory.entries.allSatisfy { $0.size == 7 })
        XCTAssertFalse(inventory.partial)
        XCTAssertTrue(try DownloadedPackageInventory.read(folder: folder, maxPackages: 1).partial)
    }
}

extension ReviewedContainerTests {
    func testInstallerInventoryDistinguishesScriptsAndNonAppPayloadWithoutFollowingLinks() throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent("InstallerInventory-" + UUID().uuidString)
        defer { try? fs.removeItem(at: root) }
        for path in ["Example.pkg/Scripts/preinstall", "Example.pkg/Scripts/nested/postinstall",
                     "Example.pkg/Payload/Library/LaunchDaemons/example.plist",
                     "Example.pkg/Payload/Example.app/Contents/MacOS/Example", "Example.pkg/Bom",
                     "Example.pkg/PackageInfo", "Distribution"] {
            let url = root.appendingPathComponent(path)
            try fs.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("inert".utf8).write(to: url)
        }
        try fs.createSymbolicLink(at: root.appendingPathComponent("Example.pkg/Scripts/outside"), withDestinationURL: URL(fileURLWithPath: "/etc"))
        let inventory = try InstallerPackageInventory.scan(root)
        XCTAssertFalse(inventory.partial)
        XCTAssertEqual(inventory.entries.filter { $0.kind == .script }.map(\.path),
                       ["Example.pkg/Scripts/nested/postinstall", "Example.pkg/Scripts/preinstall"])
        XCTAssertEqual(inventory.entries.filter { $0.kind == .payload }.map(\.path),
                       ["Example.pkg/Payload/Library/LaunchDaemons/example.plist"])
        XCTAssertEqual(inventory.entries.filter { $0.kind == .bom }.count, 1)
        XCTAssertEqual(inventory.entries.filter { $0.kind == .distribution }.count, 1)
        XCTAssertEqual(inventory.entries.filter { $0.kind == .packageInfo }.count, 1)
        XCTAssertTrue(try InstallerPackageInventory.scan(root, maxEntries: 1).partial)
        let previews = try inventory.readingTextPreviews(expanded: root).previews
        XCTAssertEqual(previews.count, 4)
        XCTAssertTrue(previews.allSatisfy { $0.text == "inert" })
        XCTAssertFalse(previews.contains { $0.path.contains("Payload") || $0.path.contains("outside") })
        let swapped = root.appendingPathComponent("Example.pkg/Scripts/preinstall")
        try fs.removeItem(at: swapped)
        try fs.createSymbolicLink(at: swapped, withDestinationURL: URL(fileURLWithPath: "/etc/passwd"))
        XCTAssertFalse(try inventory.readingTextPreviews(expanded: root).previews.contains { $0.path == "Example.pkg/Scripts/preinstall" })
    }
}

extension ReviewedContainerTests {
    func testOriginalInstallerTrustRefusesChangedAndNonXARBeforeSystemCheck() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("InstallerTrust-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = folder.appendingPathComponent("fake.pkg")
        try Data("not a package".utf8).write(to: fake)
        XCTAssertThrowsError(try PackageInspection.checkInstallerSignature(fake, expectedSHA256: String(repeating: "0", count: 64)))
        let hash = try BundleContentHash.file(at: fake).hex
        XCTAssertThrowsError(try PackageInspection.checkInstallerSignature(fake, expectedSHA256: hash))
    }
}

extension ReviewedContainerTests {
    func testInspectionFailureMessagesNameLimitsAndDoNotImplyMalware() {
        let cap = DownloadInspectionFailure.message(ArchiveZIPIndex.Rejection.archiveTooLarge)
        XCTAssertTrue(cap.contains("256 MiB"))
        let format = DownloadInspectionFailure.message(ArchiveZIPIndex.Rejection.unsupportedFormat)
        XCTAssertTrue(format.contains("ZIP64"))
        XCTAssertTrue(format.contains("not extracted"))
        XCTAssertTrue(DownloadInspectionFailure.message(ReviewedContainerSnapshot.Failure.changed).contains("changed"))
        XCTAssertTrue(DownloadInspectionFailure.message(ArchiveEntryPolicy.Rejection.unsafePath).contains("cannot be safely reconstructed"))
        XCTAssertFalse(cap.lowercased().contains("malware"))
    }
}

extension ReviewedContainerTests {
    func testPackageRootDiscoverySkipsLinksResourcesAndNestedApplications() throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent("PKGRoots-" + UUID().uuidString)
        defer { try? fs.removeItem(at: root) }
        let paths = ["A.pkg/Payload/First.app/Contents/Helpers/Child.app",
                     "B.pkg/Payload/Second.app/Contents",
                     "A.pkg/Scripts/Payload/Script.app", "A.pkg/Resources/Payload/Resource.app"]
        for path in paths { try fs.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true) }
        try fs.createSymbolicLink(at: root.appendingPathComponent("A.pkg/Payload/Link.app"), withDestinationURL: root.appendingPathComponent("B.pkg/Payload/Second.app"))
        XCTAssertEqual(Set(try DownloadedPKGInspection.applicationRoots(in: root).map(\.lastPathComponent)),
                       ["First.app", "Second.app"])
    }
}

extension ReviewedContainerTests {
    func testInitialSnapshotDigestAndReaderInputAreBoundToSameBytes() throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent("InitialSnapshot-" + UUID().uuidString)
        try fs.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fs.removeItem(at: folder) }
        let source = folder.appendingPathComponent("file.zip")
        let destination = folder.appendingPathComponent("copy.zip")
        try Data("exact bytes".utf8).write(to: source)
        let hash = try ReviewedContainerSnapshot.copy(source, to: destination)
        XCTAssertEqual(hash, try BundleContentHash.file(at: destination).hex)
        try Data("different bytes".utf8).write(to: source)
        XCTAssertNotEqual(hash, try BundleContentHash.file(at: source).hex)
        XCTAssertEqual(try Data(contentsOf: destination), Data("exact bytes".utf8))
    }
}
