import Foundation

/// Everything an application can legitimately claim ownership through.
///
/// The scan is only as honest as this: a leftover file is attributed to an app because it
/// carries one of these identifiers, not because its name reads similarly. Gathering them
/// is deliberately cheap and bounded — a handful of named directories and their Info.plists
/// — so selecting an application never pays for a walk of the whole bundle.
struct ApplicationIdentity: Sendable {
    /// An identifier the application ships inside its own bundle.
    ///
    /// A helper, XPC service or extension writes its data under *its* identifier, not the
    /// app's, which is why `~/Library/Caches/com.vendor.app.Helper` is otherwise a namespace
    /// guess. Read from the bundle, it is the app's own declaration.
    struct Component: Sendable, Hashable {
        enum Kind: String, Sendable, Hashable {
            case helper = "helper"
            case xpcService = "XPC service"
            case appExtension = "extension"
            case loginItem = "login item"
            case privilegedHelper = "privileged helper"
            case launchdJob = "bundled launchd job"
        }

        let identifier: String
        let kind: Kind
    }

    /// Another application on this Mac, for recognising data that is not exclusively ours.
    struct InstalledApplicationIdentity: Sendable, Hashable {
        let identifier: String?
        let name: String
    }

    let bundleURL: URL
    let bundleIdentifier: String?
    /// Display name, bundle name and executable name, in that order of preference.
    let names: [String]
    /// Application groups declared in the app's own signature, if it is signed.
    let applicationGroups: [String]
    /// The signing team, used to recognise a vendor's own shared components.
    let teamIdentifier: String?
    /// Helper, service, extension and privileged-helper identifiers read from the bundle.
    let components: [Component]
    /// Other installed applications, for shared-component detection. Empty when unknown.
    let otherApplications: [InstalledApplicationIdentity]

    init(bundleURL: URL, bundleIdentifier: String?, names: [String],
         applicationGroups: [String] = [], teamIdentifier: String? = nil,
         components: [Component] = [], otherApplications: [InstalledApplicationIdentity] = []) {
        self.bundleURL = bundleURL
        self.bundleIdentifier = bundleIdentifier
        var unique: [String] = []
        for name in names where name.count >= 3 && !unique.contains(name) { unique.append(name) }
        self.names = unique
        self.applicationGroups = applicationGroups
        self.teamIdentifier = teamIdentifier
        var uniqueComponents: [Component] = []
        for component in components
        where component.identifier.count >= 3 && component.identifier != bundleIdentifier
            && !uniqueComponents.contains(where: { $0.identifier == component.identifier }) {
            uniqueComponents.append(component)
        }
        self.components = uniqueComponents
        self.otherApplications = otherApplications
    }

    /// A metadata-only identity, for callers that have not read the signature or the bundle.
    init(application: InstalledApplication, metadata: BundleMetadata?, signature: CodeSignature?,
         components: [Component] = [], otherApplications: [InstalledApplicationIdentity] = []) {
        let groups: [String] = if case .array(let values)? =
            signature?.entitlements.first(where: { $0.key == "com.apple.security.application-groups" })?.value {
            values.compactMap { if case .string(let group) = $0 { group } else { nil } }
        } else { [] }
        self.init(
            bundleURL: application.url,
            bundleIdentifier: application.bundleIdentifier ?? metadata?.identifier,
            names: [metadata?.displayName, metadata?.name, metadata?.executable, application.name]
                .compactMap { $0 }
                .map { ($0 as NSString).deletingPathExtension },
            applicationGroups: groups,
            teamIdentifier: signature?.teamID,
            components: components,
            otherApplications: otherApplications
        )
    }

    /// The identifiers the app ships, read from the bundle itself.
    ///
    /// Only the directories macOS defines for these components are opened, one bundle deep
    /// inside them, so the cost does not grow with the size of the application. A bundle
    /// with no Info.plist identifier contributes nothing rather than a guess from its
    /// filename.
    static func components(inBundleAt url: URL, limit: Int = 120) -> [Component] {
        let root = url.standardizedFileURL.resolvingSymlinksInPath()
        var found: [Component] = []

        func identifier(ofBundleAt bundle: URL) -> String? {
            guard let metadata = try? BundleMetadata.read(at: bundle) else { return nil }
            return metadata.identifier.flatMap { $0.isEmpty ? nil : $0 }
        }

        /// Bundles directly inside one directory, with their kind fixed by where they sit.
        func bundles(in relative: String, kind: Component.Kind) -> [URL] {
            let directory = root.appending(path: relative)
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil) else { return [] }
            let bundles = contents.filter { ["app", "xpc", "appex"].contains($0.pathExtension) }
            for bundle in bundles.prefix(limit) {
                if let identifier = identifier(ofBundleAt: bundle) {
                    found.append(.init(identifier: identifier, kind: kind))
                }
            }
            return bundles
        }

        let nested = bundles(in: "Contents/XPCServices", kind: .xpcService)
            + bundles(in: "Contents/PlugIns", kind: .appExtension)
            + bundles(in: "Contents/Library/LoginItems", kind: .loginItem)
            + bundles(in: "Contents/Helpers", kind: .helper)
            + bundles(in: "Contents/MacOS", kind: .helper)
            + bundles(in: "Contents/Frameworks", kind: .helper)

        // Electron and Chromium apps nest their services one bundle further down, and a
        // framework may carry the XPC service that outlives the app. One extra level reaches
        // both without turning into a walk of the whole bundle.
        for bundle in nested.prefix(limit) {
            for relative in ["Contents/XPCServices", "Contents/Library/LoginItems"] {
                guard let contents = try? FileManager.default.contentsOfDirectory(
                    at: bundle.appending(path: relative), includingPropertiesForKeys: nil) else { continue }
                for child in contents.prefix(limit) where ["app", "xpc"].contains(child.pathExtension) {
                    if let identifier = identifier(ofBundleAt: child) {
                        found.append(.init(identifier: identifier,
                                           kind: relative.hasSuffix("LoginItems") ? .loginItem : .xpcService))
                    }
                }
            }
        }

        found += declaredPrivilegedHelpers(inBundleAt: root)
        found += bundledLaunchdLabels(inBundleAt: root)
        return found
    }

    /// `SMPrivilegedExecutables` keys: the helper identifiers the app is allowed to install
    /// into `/Library/PrivilegedHelperTools`, declared by the app itself.
    private static func declaredPrivilegedHelpers(inBundleAt root: URL) -> [Component] {
        let info = root.appending(path: "Contents/Info.plist")
        guard let values = try? info.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= 8 * 1024 * 1024,
              let data = try? Data(contentsOf: info, options: .mappedIfSafe),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: Any],
              let executables = plist["SMPrivilegedExecutables"] as? [String: Any]
        else { return [] }
        return executables.keys.sorted().map { .init(identifier: $0, kind: .privilegedHelper) }
    }

    /// Labels of launchd jobs the app ships for `SMAppService`, which it registers on launch.
    private static func bundledLaunchdLabels(inBundleAt root: URL) -> [Component] {
        var labels: [Component] = []
        for relative in ["Contents/Library/LaunchAgents", "Contents/Library/LaunchDaemons"] {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: root.appending(path: relative), includingPropertiesForKeys: nil) else { continue }
            for job in contents where job.pathExtension == "plist" {
                guard let values = try? job.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, (values.fileSize ?? .max) <= 1024 * 1024,
                      let data = try? Data(contentsOf: job, options: .mappedIfSafe),
                      let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                        as? [String: Any] else { continue }
                // The label is the identity launchd knows the job by; the filename is only a
                // convention, so it is not used as a fallback.
                if let label = plist["Label"] as? String, !label.isEmpty {
                    labels.append(.init(identifier: label, kind: .launchdJob))
                }
            }
        }
        return labels
    }
}

extension ApplicationIdentity {
    /// The same identity with the identifiers the bundle declares, read from disk.
    ///
    /// Kept separate from the initialiser so the cheap identity can be built on the main
    /// actor from data already in hand, and the disk reads happen in the analyzer's task.
    func readingComponentsFromBundle() -> ApplicationIdentity {
        ApplicationIdentity(
            bundleURL: bundleURL,
            bundleIdentifier: bundleIdentifier,
            names: names,
            applicationGroups: applicationGroups,
            teamIdentifier: teamIdentifier,
            components: components + Self.components(inBundleAt: bundleURL),
            otherApplications: otherApplications
        )
    }
}
