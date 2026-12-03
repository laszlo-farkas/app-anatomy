import Foundation

/// Reads Apple's `PrivacyInfo.xcprivacy` files.
///
/// The parser is deliberately forgiving about shape and strict about meaning. A manifest with a
/// missing section, an unexpected type or a key nobody has seen before is still read for
/// everything it does say, and what it does not say stays absent rather than becoming a default.
/// A file that cannot be parsed at all produces a manifest that reports the failure, because
/// "this component ships a manifest we could not read" is a different answer from "this component
/// ships no manifest", and a reader needs both.
///
/// Nothing here interprets. `NSPrivacyTracking` being true is recorded as a declaration of
/// tracking; whether anybody was tracked is not a question a plist can answer.
enum PrivacyManifestParser {
    static let fileName = "PrivacyInfo.xcprivacy"

    /// Manifests are small. The ceiling keeps a mislabelled file from being read into memory.
    static let maximumBytes = 4 * 1024 * 1024

    private static let knownKeys: Set<String> = [
        "NSPrivacyTracking", "NSPrivacyTrackingDomains",
        "NSPrivacyCollectedDataTypes", "NSPrivacyAccessedAPITypes"
    ]

    /// Reads one manifest from disk. Throws only when the file cannot be read at all; a file that
    /// reads but does not parse comes back as a manifest carrying its own issue.
    static func read(at url: URL, path: String, component: String,
                     kind: PrivacyComponent.Kind) throws -> PrivacyManifest {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadInvalidFileName) }
        guard (values.fileSize ?? Int.max) <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        return parse(data, path: path, component: component, kind: kind)
    }

    static func parse(_ data: Data, path: String, component: String,
                      kind: PrivacyComponent.Kind) -> PrivacyManifest {
        func failed(_ reason: String) -> PrivacyManifest {
            PrivacyManifest(path: path, component: component, componentKind: kind, tracking: nil,
                            trackingDomains: [], collectedDataTypes: [], requiredReasonAPIs: [],
                            unknownKeys: [], issue: reason)
        }

        let plist: Any
        do {
            plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            return failed("The privacy manifest could not be parsed: \(error.localizedDescription)")
        }
        guard let root = plist as? [String: Any] else {
            return failed("The privacy manifest is not a dictionary, so nothing in it can be read.")
        }

        // A tracking flag that is absent is not false. Apple's own template omits it, and
        // printing "Tracking: No" for a file that never mentioned tracking would be an invention.
        let tracking = (root["NSPrivacyTracking"] as? NSNumber)?.boolValue
        let domains = strings(root["NSPrivacyTrackingDomains"])

        let dataTypes = dictionaries(root["NSPrivacyCollectedDataTypes"]).compactMap { entry -> PrivacyDataType? in
            guard let identifier = entry["NSPrivacyCollectedDataType"] as? String, !identifier.isEmpty else { return nil }
            let known = PrivacyCatalog.isKnownDataType(identifier)
            let described = PrivacyCatalog.dataType(identifier)
            return PrivacyDataType(
                identifier: identifier, displayName: described.name, group: described.group,
                linkedToUser: (entry["NSPrivacyCollectedDataTypeLinked"] as? NSNumber)?.boolValue ?? false,
                usedForTracking: (entry["NSPrivacyCollectedDataTypeTracking"] as? NSNumber)?.boolValue ?? false,
                purposes: strings(entry["NSPrivacyCollectedDataTypePurposes"]).map(PrivacyCatalog.purpose),
                isKnown: known)
        }

        let apis = dictionaries(root["NSPrivacyAccessedAPITypes"]).compactMap { entry -> RequiredReasonAPI? in
            guard let identifier = entry["NSPrivacyAccessedAPIType"] as? String, !identifier.isEmpty else { return nil }
            let reasons = strings(entry["NSPrivacyAccessedAPITypeReasons"]).map {
                RequiredReasonAPI.Reason(code: $0, explanation: PrivacyCatalog.reason($0))
            }
            return RequiredReasonAPI(identifier: identifier,
                                     displayName: PrivacyCatalog.apiCategory(identifier),
                                     reasons: reasons,
                                     isKnown: PrivacyCatalog.isKnownAPICategory(identifier))
        }

        // Anything Apple adds later is kept by name rather than discarded, so a manifest written
        // against a newer schema is still reported honestly instead of appearing empty.
        let unknown = root.keys.filter { !knownKeys.contains($0) }.sorted()

        var issue: String?
        if root["NSPrivacyTracking"] != nil, tracking == nil {
            issue = "NSPrivacyTracking is present but is not a boolean, so no tracking declaration was read."
        }

        return PrivacyManifest(path: path, component: component, componentKind: kind,
                               tracking: tracking, trackingDomains: domains,
                               collectedDataTypes: dataTypes, requiredReasonAPIs: apis,
                               unknownKeys: unknown, issue: issue)
    }

    /// Where a bundle of a given shape keeps its manifest.
    ///
    /// Frameworks version their resources and applications do not, so both layouts are tried.
    /// The relative paths are returned rather than the first hit, because a bundle may ship the
    /// file in more than one place and the caller decides what to do about that.
    static let searchPaths = ["Contents/Resources/\(fileName)",
                              "Resources/\(fileName)",
                              "Versions/Current/Resources/\(fileName)",
                              "Versions/A/Resources/\(fileName)",
                              fileName]

    // MARK: - Typed reads

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func dictionaries(_ value: Any?) -> [[String: Any]] {
        (value as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }
}
