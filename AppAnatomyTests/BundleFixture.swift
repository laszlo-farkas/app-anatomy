import Foundation

/// Builds bundles on disk, so the bundle inspection can be tested against shapes this Mac does
/// not happen to have installed.
///
/// The cases that matter most are the ones nobody ships on purpose: a bundle with no Info.plist,
/// one whose declared executable is missing, a symlink that points at itself, a folder macOS has
/// never defined a meaning for. Finding those among installed applications is luck. Building
/// them is a test.
struct BundleFixture {
    let root: URL

    init(name: String) throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("AppAnatomyBundleFixtures-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Removes the whole temporary tree, not just the bundle, so nothing is left behind.
    func remove() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    @discardableResult
    func directory(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ relative: String, contents: Data = Data("resource".utf8), executable: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url)
        if executable {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return url
    }

    /// Writes an Info.plist. `format` is a parameter because binary and XML plists take
    /// different paths through the parser and both are shipped by real applications.
    @discardableResult
    func infoPlist(_ info: [String: Any], at relative: String = "Contents/Info.plist",
                   format: PropertyListSerialization.PropertyListFormat = .xml) throws -> URL {
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: format, options: 0)
        return try file(relative, contents: data)
    }

    /// Writes an unparseable Info.plist, for the "metadata unavailable, structure still readable" case.
    @discardableResult
    func corruptInfoPlist(at relative: String = "Contents/Info.plist") throws -> URL {
        try file(relative, contents: Data("this is not a property list".utf8))
    }

    @discardableResult
    func symlink(_ relative: String, to target: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        return url
    }

    /// A nested bundle with its own Info.plist — a framework, an XPC service, an appex, a helper.
    @discardableResult
    func nestedBundle(_ relative: String, identifier: String, executable: String?,
                      extra: [String: Any] = [:], versioned: Bool = false) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        var info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleName": url.deletingPathExtension().lastPathComponent]
        if let executable { info["CFBundleExecutable"] = executable }
        for (key, value) in extra { info[key] = value }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        if versioned {
            // A framework's physical layout: everything under Versions/A, with symlinks at the top.
            try file("\(relative)/Versions/A/Resources/Info.plist", contents: data)
            if let executable {
                try file("\(relative)/Versions/A/\(executable)", contents: machO(), executable: true)
                try symlink("\(relative)/\(executable)", to: "Versions/Current/\(executable)")
            }
            try symlink("\(relative)/Versions/Current", to: "A")
            try symlink("\(relative)/Resources", to: "Versions/Current/Resources")
        } else {
            try file("\(relative)/Contents/Info.plist", contents: data)
            if let executable {
                try file("\(relative)/Contents/MacOS/\(executable)", contents: machO(), executable: true)
            }
        }
        return url
    }

    /// A minimal but real 64-bit Mach-O executable header, so the file scan reads an architecture
    /// out of it the way it would from a shipped binary.
    func machO(cpu: UInt32 = 0x0100000c, minimumOS: (major: UInt32, minor: UInt32)? = (14, 0)) -> Data {
        var fixture = MachOFixture(cpu: cpu, subtype: 0, fileType: 2)
        if let minimumOS {
            fixture.add(MachOFixture.buildVersion(platform: 1, minimum: minimumOS.major << 16 | minimumOS.minor << 8,
                                                  sdk: minimumOS.major << 16 | minimumOS.minor << 8))
        }
        return fixture.data()
    }
}
