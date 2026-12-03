import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// What the analysis says about a binary whose every byte the test controls.
final class MachOAnatomyTests: XCTestCase {
    private var scratch = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("MachOAnatomy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func write(_ data: Data, to relativePath: String = UUID().uuidString) throws -> URL {
        let url = scratch.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// An executable carrying the load commands an application binary normally carries.
    private func executableFixture() -> MachOFixture {
        var fixture = MachOFixture()
        fixture.add(MachOFixture.segment("__PAGEZERO", virtualSize: 0x100000000, fileSize: 0, protection: 0))
        fixture.add(MachOFixture.segment("__TEXT", fileSize: 0x4000, protection: 5, sections: ["__text", "__swift5_types", "__cstring"]))
        fixture.add(MachOFixture.segment("__DATA_CONST", fileOffset: 0x4000, fileSize: 0x1000, protection: 3, sections: ["__objc_classlist"]))
        fixture.add(MachOFixture.buildVersion(minimum: 0x000d0000, sdk: 0x000f0400, tools: [(2, 0x00060000), (3, 0x04b00000)]))
        fixture.add(MachOFixture.uuid(Array(0..<16)))
        fixture.add(MachOFixture.sourceVersion(1 << 40 | 2 << 30 | 3 << 20))
        fixture.add(MachOFixture.dylinker("/usr/lib/dyld"))
        fixture.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib", current: 0x05500000))
        fixture.add(MachOFixture.dylib("/usr/lib/swift/libswiftCore.dylib"))
        fixture.add(MachOFixture.dylib("/usr/lib/libc++.1.dylib"))
        fixture.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0x80000018))
        fixture.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        fixture.add(MachOFixture.codeSignature(offset: 0x5000, size: 0x2000))
        fixture.add(MachOFixture.symtab(symbols: 120))
        fixture.add(MachOFixture.dysymtab(local: 0, defined: 12, undefined: 108))
        fixture.add(MachOFixture.mainCommand())
        fixture.add(MachOFixture.unknown())
        return fixture
    }

    func testThinExecutableIsDescribedInFull() throws {
        let url = try write(executableFixture().data())
        let binary = try MachOInspector.details(at: url)
        XCTAssertFalse(binary.isUniversal)
        XCTAssertEqual(binary.architectures, ["arm64"])
        XCTAssertEqual(binary.support, .appleSilicon)
        let slice = try XCTUnwrap(binary.primarySlice)

        XCTAssertEqual(slice.header.magic, "MH_MAGIC_64")
        XCTAssertTrue(slice.header.isLittleEndian)
        XCTAssertEqual(slice.header.cpuTypeName, "ARM64")
        XCTAssertEqual(slice.header.cpuSubtypeName, "ARM64_ALL")
        XCTAssertEqual(slice.header.fileType.title, "Executable")
        XCTAssertEqual(slice.header.fileType.constant, "MH_EXECUTE")
        XCTAssertEqual(slice.header.loadCommandCount, 17)
        XCTAssertEqual(slice.header.flags.map(\.name), ["NOUNDEFS", "DYLDLINK", "TWOLEVEL", "PIE"])

        XCTAssertEqual(slice.build.platform, "macOS")
        XCTAssertEqual(slice.build.minimumOS, "13.0")
        XCTAssertEqual(slice.build.sdk, "15.4")
        XCTAssertEqual(slice.build.tools, ["Swift 6.0", "ld 1200.0"])
        XCTAssertEqual(slice.build.uuid, "00010203-0405-0607-0809-0A0B0C0D0E0F")
        XCTAssertEqual(slice.build.sourceVersion, "1.2.3")
        XCTAssertEqual(slice.build.source, "LC_BUILD_VERSION")
        XCTAssertEqual(slice.dynamicLinker, "/usr/lib/dyld")

        XCTAssertEqual(slice.dependencies.count, 4)
        let system = try XCTUnwrap(slice.dependencies.first)
        XCTAssertEqual(system.name, "libSystem.B.dylib")
        XCTAssertEqual(system.currentVersion, "1360.0")
        XCTAssertEqual(system.classification, .systemLibrary)
        let weak = try XCTUnwrap(slice.dependencies.last)
        XCTAssertEqual(weak.kind, .weak)
        XCTAssertTrue(weak.isWeak)
        XCTAssertEqual(weak.name, "Widget.framework")
        XCTAssertEqual(weak.classification, .unresolved)
        XCTAssertEqual(slice.runtimeSearchPaths.map(\.path), ["@executable_path/../Frameworks"])

        XCTAssertEqual(slice.segments.map(\.name), ["__PAGEZERO", "__TEXT", "__DATA_CONST"])
        XCTAssertEqual(slice.segments[1].protection, "Read + Execute")
        XCTAssertEqual(slice.segments[2].protection, "Read + Write")
        XCTAssertEqual(slice.segments[1].sections.map(\.name), ["__text", "__swift5_types", "__cstring"])
        XCTAssertEqual(slice.segments[1].sections[0].segment, "__TEXT")

        XCTAssertEqual(slice.runtime.swift, .detected)
        XCTAssertEqual(slice.runtime.objectiveC, .detected)
        XCTAssertEqual(slice.runtime.cFamily, .likely)
        XCTAssertTrue(slice.runtime.evidence.contains { $0.description.contains("__swift5_types") })
        XCTAssertTrue(slice.runtime.evidence.contains { $0.description.contains("libswiftCore") })

        XCTAssertEqual(slice.symbols?.total, 120)
        XCTAssertEqual(slice.symbols?.undefinedCount, 108)
        XCTAssertEqual(slice.symbols?.hasLocalSymbols, false)

        XCTAssertTrue(slice.security.hasCodeSignature)
        XCTAssertEqual(slice.security.codeSignatureBytes, 0x2000)
        XCTAssertTrue(slice.security.isPositionIndependent)
        XCTAssertFalse(slice.security.allowsStackExecution)
        XCTAssertEqual(slice.security.encryption, .unknown)

        XCTAssertTrue(slice.loadCommands.contains { $0.name == "LC_MAIN" })
        XCTAssertTrue(slice.loadCommands.contains { $0.name == "Unknown (0x7fff0001)" })
    }

    /// A library names itself, and the pre-2018 version command still has to be understood.
    func testDynamicLibraryReportsItsInstallNameAndOlderVersionCommand() throws {
        var fixture = MachOFixture(cpu: 0x01000007, subtype: 3, fileType: 6, flags: 0x00100085)
        fixture.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0xd))
        fixture.add(MachOFixture.versionMin(minimum: 0x000a0d00, sdk: 0x000a0e00))
        fixture.add(MachOFixture.encryption(id: 0))
        let binary = try MachOInspector.details(at: try write(fixture.data()))
        let slice = try XCTUnwrap(binary.slices.first)
        XCTAssertEqual(binary.support, .intel)
        XCTAssertEqual(slice.architecture, "x86_64")
        XCTAssertEqual(slice.header.fileType.constant, "MH_DYLIB")
        XCTAssertEqual(slice.identifier, "@rpath/Widget.framework/Versions/A/Widget")
        XCTAssertTrue(slice.dependencies.isEmpty, "An identity command is not a dependency.")
        XCTAssertEqual(slice.build.minimumOS, "10.13")
        XCTAssertEqual(slice.build.sdk, "10.14")
        XCTAssertEqual(slice.build.source, "LC_VERSION_MIN_MACOSX")
        XCTAssertEqual(slice.security.encryption, .no)
        XCTAssertFalse(slice.security.isPositionIndependent)
    }

    func testBundleAndUnrecognisedFileTypes() throws {
        var bundle = MachOFixture(fileType: 8)
        bundle.add(MachOFixture.buildVersion(minimum: 0x000e0000, sdk: 0x000e0000))
        let bundleSlice = try XCTUnwrap(try MachOInspector.details(at: try write(bundle.data())).slices.first)
        XCTAssertEqual(bundleSlice.header.fileType.title, "Bundle")
        XCTAssertEqual(bundleSlice.header.fileType.constant, "MH_BUNDLE")

        var strange = MachOFixture(fileType: 99)
        strange.add(MachOFixture.unknown())
        let strangeSlice = try XCTUnwrap(try MachOInspector.details(at: try write(strange.data())).slices.first)
        XCTAssertEqual(strangeSlice.header.fileType.title, "Unrecognised Type")
        XCTAssertEqual(strangeSlice.header.fileType.constant, "0x00000063")
    }

    func testUniversalBinaryKeepsEachSliceSeparately() throws {
        var arm = MachOFixture()
        arm.add(MachOFixture.buildVersion(minimum: 0x000d0000, sdk: 0x000f0400))
        arm.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        var intel = MachOFixture(cpu: 0x01000007, subtype: 3)
        intel.add(MachOFixture.buildVersion(minimum: 0x000c0000, sdk: 0x000f0400))
        let url = try write(MachOFixture.universal([
            (0x0100000c, 0, arm.data()), (0x01000007, 3, intel.data()),
        ]))

        XCTAssertEqual(try MachOInspector.architectures(at: url), ["arm64", "x86_64"])
        let binary = try MachOInspector.details(at: url)
        XCTAssertTrue(binary.isUniversal)
        XCTAssertEqual(binary.support, .universal)
        XCTAssertEqual(binary.support.note, "Runs natively on both Apple Silicon and Intel Macs.")
        XCTAssertEqual(binary.slices.count, 2)
        XCTAssertEqual(binary.slices[0].offset, 0x4000)
        XCTAssertEqual(binary.slices[0].minimumOS, "13.0")
        XCTAssertEqual(binary.slices[1].minimumOS, "12.0")
        XCTAssertEqual(binary.slices[1].dependencies.count, 0)
        XCTAssertGreaterThan(binary.slices[1].offset, binary.slices[0].offset)
    }

    /// Install names are followed the way dyld follows them, against a bundle built for the test.
    func testDependenciesAreResolvedThroughRpathAndLoaderPath() throws {
        let application = scratch.appendingPathComponent("Demo.app")
        var library = MachOFixture(fileType: 6)
        library.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0xd))
        _ = try write(library.data(), to: "Demo.app/Contents/Frameworks/Widget.framework/Versions/A/Widget")
        _ = try write(library.data(), to: "Demo.app/Contents/Resources/libhelper.dylib")

        var executable = MachOFixture()
        executable.add(MachOFixture.rpath("@executable_path/../Frameworks"))
        executable.add(MachOFixture.rpath("@loader_path/../Nowhere"))
        executable.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget"))
        executable.add(MachOFixture.dylib("@loader_path/../Resources/libhelper.dylib"))
        executable.add(MachOFixture.dylib("@rpath/Missing.framework/Missing"))
        executable.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        executable.add(MachOFixture.dylib("/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit"))
        executable.add(MachOFixture.dylib("/opt/local/lib/libelsewhere.dylib"))
        let url = try write(executable.data(), to: "Demo.app/Contents/MacOS/Demo")

        let slice = try XCTUnwrap(try MachOInspector.details(at: url).slices.first)
        let byName = Dictionary(uniqueKeysWithValues: slice.dependencies.map { ($0.name, $0) })

        let widget = try XCTUnwrap(byName["Widget.framework"])
        XCTAssertEqual(widget.classification, .embeddedFramework)
        XCTAssertEqual(widget.resolvedPath,
                       application.appendingPathComponent("Contents/Frameworks/Widget.framework/Versions/A/Widget").path)
        XCTAssertTrue(widget.resolution.contains { $0.contains("@executable_path/../Frameworks") })
        XCTAssertTrue(widget.resolution.contains { $0.hasPrefix("Found ") })

        let helper = try XCTUnwrap(byName["libhelper.dylib"])
        XCTAssertEqual(helper.classification, .embeddedLibrary)
        XCTAssertEqual(helper.resolvedPath, application.appendingPathComponent("Contents/Resources/libhelper.dylib").path)

        let missing = try XCTUnwrap(byName["Missing.framework"])
        XCTAssertEqual(missing.classification, .unresolved)
        XCTAssertNil(missing.resolvedPath)
        XCTAssertTrue(missing.resolution.contains { $0.contains("No runtime search path led to a file") })

        // Apple's libraries live in the dyld shared cache, so no file on disk is expected.
        let libSystem = try XCTUnwrap(byName["libSystem.B.dylib"])
        XCTAssertEqual(libSystem.classification, .systemLibrary)
        XCTAssertTrue(libSystem.resolution.contains { $0.contains("shared cache") })
        XCTAssertEqual(byName["AppKit.framework"]?.classification, .systemFramework)
        XCTAssertEqual(byName["libelsewhere.dylib"]?.classification, .unresolved)

        XCTAssertEqual(slice.runtimeSearchPaths.count, 2)
        XCTAssertEqual(slice.runtimeSearchPaths[0].expanded,
                       application.appendingPathComponent("Contents/Frameworks").path)
        XCTAssertTrue(slice.runtimeSearchPaths[0].exists)
        XCTAssertFalse(slice.runtimeSearchPaths[1].exists)
    }

    /// A helper application three folders down still loads what the outer bundle ships.
    func testHelperInsideAnApplicationSeesItsFrameworksAsEmbedded() throws {
        var library = MachOFixture(fileType: 6)
        library.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget", command: 0xd))
        _ = try write(library.data(), to: "Demo.app/Contents/Frameworks/Widget.framework/Versions/A/Widget")

        var helper = MachOFixture()
        helper.add(MachOFixture.rpath("@executable_path/../../.."))
        helper.add(MachOFixture.dylib("@rpath/Widget.framework/Versions/A/Widget"))
        let url = try write(helper.data(), to: "Demo.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")

        let slice = try XCTUnwrap(try MachOInspector.details(at: url).slices.first)
        let widget = try XCTUnwrap(slice.dependencies.first)
        XCTAssertEqual(widget.classification, .embeddedFramework)
        XCTAssertEqual(widget.resolvedPath,
                       scratch.appendingPathComponent("Demo.app/Contents/Frameworks/Widget.framework/Versions/A/Widget").path)
    }

    /// Nothing to look at means the answer is Unknown, not No.
    func testRuntimeDetectionStaysAtTheStrengthOfTheEvidence() throws {
        var plain = MachOFixture()
        plain.add(MachOFixture.segment("__TEXT", sections: ["__text"]))
        plain.add(MachOFixture.dylib("/usr/lib/libSystem.B.dylib"))
        let plainSlice = try XCTUnwrap(try MachOInspector.details(at: try write(plain.data())).slices.first)
        XCTAssertEqual(plainSlice.runtime.swift, .notFound)
        XCTAssertEqual(plainSlice.runtime.objectiveC, .notFound)
        XCTAssertEqual(plainSlice.runtime.cFamily, .unknown)

        var empty = MachOFixture()
        empty.add(MachOFixture.uuid(Array(repeating: 0, count: 16)))
        let emptySlice = try XCTUnwrap(try MachOInspector.details(at: try write(empty.data())).slices.first)
        XCTAssertEqual(emptySlice.runtime.swift, .unknown)
        XCTAssertEqual(emptySlice.runtime.objectiveC, .unknown)
    }

    func testFilesThatAreNotMachOAreReportedRatherThanRefused() throws {
        let text = try write(Data("#!/bin/sh\necho hello\n".utf8))
        XCTAssertEqual(try MachOInspector.details(at: text).slices.count, 0)
        XCTAssertEqual(try MachOInspector.architectures(at: text), [])

        var archive = Data("!<arch>\n".utf8)
        archive.append(Data(repeating: 0x20, count: 64))
        let archiveURL = try write(archive)
        XCTAssertTrue(try MachOInspector.header(at: archiveURL).isStaticArchive)
        XCTAssertEqual(try MachOInspector.details(at: archiveURL).slices.count, 0)
    }

    /// The cache must not outlive the file it describes.
    func testCacheReanalysesAChangedFile() async throws {
        let cache = MachOCache(maximumEntries: 2)
        var executable = MachOFixture()
        executable.add(MachOFixture.buildVersion(minimum: 0x000d0000, sdk: 0x000f0400))
        let url = try write(executable.data(), to: "Changing")
        let first = try await cache.details(at: url)
        let repeated = try await cache.details(at: url)
        XCTAssertEqual(first, repeated)
        XCTAssertEqual(first.primarySlice?.header.fileType.constant, "MH_EXECUTE")

        var library = MachOFixture(fileType: 6)
        library.add(MachOFixture.dylib("@rpath/Widget", command: 0xd))
        try library.data().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: url.path)
        let second = try await cache.details(at: url)
        XCTAssertEqual(second.primarySlice?.header.fileType.constant, "MH_DYLIB")
    }
}
