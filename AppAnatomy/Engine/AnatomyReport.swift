import Foundation

struct AnatomyNode: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case directory = "Folder", file = "File", symbolicLink = "Symbolic Link"
        /// A folder that exists but could not be opened. Distinct from an empty one: the
        /// reader has to know the difference between "nothing is here" and "I was not
        /// allowed to look", because only one of those makes the totals below incomplete.
        case accessRestricted = "Access Restricted"
        case bundle = "Bundle"
        case executable = "Executable", framework = "Framework", plugin = "Plug-in"
        case staticLibrary = "Static Library"
        case xpcService = "XPC Service", application = "Application", library = "Dynamic Library"

        var symbol: String {
            switch self {
            case .directory, .bundle: "folder"
            case .accessRestricted: "lock.doc"
            case .file: "doc"
            case .symbolicLink: "link"
            case .executable, .library, .staticLibrary: "terminal"
            case .framework: "square.stack.3d.up"
            case .plugin: "puzzlepiece.extension"
            case .xpcService: "point.3.connected.trianglepath.dotted"
            case .application: "macwindow"
            }
        }
    }

    let id: String
    let url: URL
    let kind: Kind
    let bytes: Int64
    let architectures: [String]
    let children: [AnatomyNode]?
    /// When the file was last written. Basic metadata a reader expects of any file listing;
    /// `nil` where the filesystem did not answer, which is not the same as the epoch.
    let modifiedAt: Date?
    /// Whether the file carries the executable bit, which is not the same as being a binary:
    /// a shell script is executable and a stripped `.dylib` usually is not.
    let isExecutable: Bool

    /// Defaulted so the fixtures and the view's filtered copies do not have to restate
    /// metadata they have no opinion about.
    init(id: String, url: URL, kind: Kind, bytes: Int64, architectures: [String],
         children: [AnatomyNode]?, modifiedAt: Date? = nil, isExecutable: Bool = false) {
        self.id = id
        self.url = url
        self.kind = kind
        self.bytes = bytes
        self.architectures = architectures
        self.children = children
        self.modifiedAt = modifiedAt
        self.isExecutable = isExecutable
    }

    var components: [AnatomyNode] {
        let own: [AnatomyNode] = [.executable, .framework, .plugin, .xpcService, .application, .library, .staticLibrary].contains(kind) ? [self] : []
        return own + (children ?? []).flatMap(\.components)
    }
}

struct AnatomyReport: Sendable {
    let root: AnatomyNode
    let metadata: BundleMetadata?
    let metadataIssue: String?
    let modificationDate: Date?
    let fileCount: Int
    let issues: [String]
    let inspectedAt: Date
    var launchd: LaunchdDeclaration.BundledSnapshot = .unavailable
}


extension AnatomyReport {
    /// Display names and real metadata survive, but the path scheme can never
    /// be mistaken for a Finder path after the private tree has been removed.
    func archivePresentation(memberPath: String) -> AnatomyReport {
        let base = root.url.path
        func redact(_ value: String) -> String { value.replacingOccurrences(of: base, with: memberPath) }
        func project(_ node: AnatomyNode) -> AnatomyNode {
            var address = URLComponents()
            address.scheme = "app-anatomy-archive"
            address.path = "/" + memberPath + (node.id == "." ? "" : "/" + node.id)
            return AnatomyNode(id: node.id, url: address.url ?? URL(string: "app-anatomy-archive:unavailable")!,
                kind: node.kind, bytes: node.bytes, architectures: node.architectures,
                children: node.children?.map(project), modifiedAt: node.modifiedAt, isExecutable: node.isExecutable)
        }
        return AnatomyReport(root: project(root), metadata: metadata, metadataIssue: metadataIssue.map(redact),
                             modificationDate: modificationDate, fileCount: fileCount,
                             issues: issues.map(redact), inspectedAt: inspectedAt, launchd: launchd)
    }
}
