import Foundation
import Darwin

struct AnatomyEngine: Sendable {
    /// Bounds protect the inspector from unusually large or deeply nested bundles.
    var maximumNodes = 100_000
    var maximumDepth = 64

    func inspect(at url: URL) throws -> AnatomyReport {
        let root = url.standardizedFileURL
        let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        try Task.checkCancellation()
        let launchdRoot = LaunchdDeclaration.rootWitness(root)
        let metadata: BundleMetadata?
        let metadataIssue: String?
        do {
            metadata = try BundleMetadata.read(at: root)
            metadataIssue = nil
        } catch {
            metadata = nil
            metadataIssue = "Info.plist could not be read: \(error.localizedDescription)"
        }
        let modificationDate = try? root.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        var remaining = maximumNodes
        var fileCount = 0
        var issues: [String] = []
        var launchdFiles: [String: stat] = [:]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey,
                                         .fileSizeKey, .isExecutableKey, .contentModificationDateKey]

        func visit(_ location: URL, relative: String, depth: Int) throws -> AnatomyNode? {
            try Task.checkCancellation()
            guard remaining > 0, depth <= maximumDepth else {
                if issues.last != "Inspection limit reached; results are partial." {
                    issues.append("Inspection limit reached; results are partial.")
                }
                return nil
            }
            remaining -= 1
            do {
                let values = try location.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    return AnatomyNode(id: relative, url: location, kind: .symbolicLink, bytes: 0, architectures: [], children: nil)
                }
                if values.isDirectory == true {
                    let urls: [URL]
                    do {
                        urls = try FileManager.default.contentsOfDirectory(at: location, includingPropertiesForKeys: Array(keys))
                            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    } catch {
                        // The folder is there; this process may not read it. Reporting it as
                        // empty would understate the bundle and hide why the total is short.
                        if location == root { throw error }
                        issues.append("\(relative): \(error.localizedDescription)")
                        return AnatomyNode(id: relative, url: location, kind: .accessRestricted,
                                           bytes: 0, architectures: [], children: nil)
                    }
                    var children: [AnatomyNode] = []
                    for child in urls {
                        guard remaining > 0 else {
                            issues.append("Inspection limit reached at \(relative); results are partial.")
                            break
                        }
                        if let node = try visit(child, relative: relative == "." ? child.lastPathComponent : relative + "/" + child.lastPathComponent, depth: depth + 1) { children.append(node) }
                    }
                    return AnatomyNode(id: relative, url: location, kind: kind(location, directory: true),
                                       bytes: children.reduce(0) { $0 + $1.bytes }, architectures: [], children: children,
                                       modifiedAt: values.contentModificationDate)
                }
                guard values.isRegularFile == true else { return nil }
                // Only the two fixed launchd folders need these ephemeral
                // physical file identities; bound the bookkeeping as well.
                if launchdFiles.count < 128, let witness = LaunchdDeclaration.fileWitness(location, relativePath: relative) {
                    launchdFiles[relative] = witness
                }
                fileCount += 1
                var architectures: [String] = []
                var isArchive = false
                do {
                    let header = try MachOInspector.header(at: location)
                    architectures = header.architectures
                    isArchive = header.isStaticArchive
                }
                catch is CancellationError { throw CancellationError() }
                catch { issues.append("\(relative): \(error.localizedDescription)") }
                return AnatomyNode(id: relative, url: location,
                                   kind: isArchive ? .staticLibrary : (architectures.isEmpty && values.isExecutable != true ? .file : kind(location, directory: false)),
                                   bytes: Int64(values.fileSize ?? 0), architectures: architectures, children: nil,
                                   modifiedAt: values.contentModificationDate,
                                   isExecutable: values.isExecutable == true)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if location == root { throw error }
                issues.append("\(relative): \(error.localizedDescription)")
                return nil
            }
        }

        guard let node = try visit(root, relative: ".", depth: 0) else { throw CocoaError(.fileReadUnknown) }
        let launchd = launchdRoot.map { LaunchdDeclaration.bundled(in: root, expectedRoot: $0, inventory: node, fileWitnesses: launchdFiles) } ?? .unavailable
        try Task.checkCancellation()
        return AnatomyReport(root: node, metadata: metadata, metadataIssue: metadataIssue, modificationDate: modificationDate, fileCount: fileCount, issues: issues, inspectedAt: Date(), launchd: launchd)
    }

    private func kind(_ url: URL, directory: Bool) -> AnatomyNode.Kind {
        switch url.pathExtension.lowercased() {
        case "framework" where directory: .framework
        case "appex" where directory, "plugin" where directory: .plugin
        case "bundle" where directory: .bundle
        case "xpc" where directory: .xpcService
        case "app" where directory: .application
        case "dylib" where !directory: .library
        default: directory ? .directory : .executable
        }
    }
}
