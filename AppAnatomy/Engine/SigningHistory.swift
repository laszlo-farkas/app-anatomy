import Foundation

/// What this Mac has seen the same application signed with, over time.
///
/// One signature is a photograph; a sequence of them is the only way to see that something
/// moved. A Team ID that changes between two releases is the clearest example: neither build is
/// suspicious on its own, and the two together are worth a second look. An acquisition, a
/// reissued certificate and a supply-chain compromise all produce exactly this, which is why
/// the observation says what changed and stops there.
///
/// History is built only from applications the reader has actually inspected on this Mac. It is
/// local, it is not fetched from anywhere, and an absence of entries means nobody looked yet.
struct SigningHistoryEntry: Sendable, Equatable, Codable, Identifiable {
    let bundleIdentifier: String
    let version: String?
    let teamIdentifier: String?
    let signer: String?
    let signatureType: SignatureType
    let cdHash: String?
    let notarization: String
    let path: String
    let firstSeen: Date
    let lastSeen: Date

    var id: String { "\(bundleIdentifier)\u{1}\(version ?? "")\u{1}\(cdHash ?? path)" }

    /// The record a report makes of itself, or nothing when there is no identifier to file under.
    init?(_ anatomy: CodeSignatureAnatomy, now: Date = Date()) {
        guard let identifier = anatomy.bundleIdentifier ?? anatomy.signingIdentifier,
              // A report with no determined signature state is not a record of what this Mac
              // saw signed; it is a record of a question that went unanswered.
              !identifier.isEmpty, anatomy.status != nil else { return nil }
        self.bundleIdentifier = identifier
        self.version = anatomy.bundleVersion
        self.teamIdentifier = anatomy.teamIdentifier
        self.signer = anatomy.signer?.commonName
        self.signatureType = anatomy.signatureType
        self.cdHash = anatomy.cdHash
        self.notarization = anatomy.distribution.rawValue
        self.path = anatomy.url.path
        self.firstSeen = now
        self.lastSeen = now
    }

    /// The same build seen again: the first sighting is kept, the last one moves.
    func seenAgain(at date: Date) -> SigningHistoryEntry {
        SigningHistoryEntry(bundleIdentifier: bundleIdentifier, version: version,
                            teamIdentifier: teamIdentifier, signer: signer, signatureType: signatureType,
                            cdHash: cdHash, notarization: notarization, path: path,
                            firstSeen: firstSeen, lastSeen: date)
    }

    private init(bundleIdentifier: String, version: String?, teamIdentifier: String?, signer: String?,
                 signatureType: SignatureType, cdHash: String?, notarization: String, path: String,
                 firstSeen: Date, lastSeen: Date) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.teamIdentifier = teamIdentifier
        self.signer = signer
        self.signatureType = signatureType
        self.cdHash = cdHash
        self.notarization = notarization
        self.path = path
        self.firstSeen = firstSeen
        self.lastSeen = lastSeen
    }
}

enum SigningHistory {
    /// Adds one sighting to a list, oldest first, without duplicating a build already there.
    static func recording(_ entry: SigningHistoryEntry, in entries: [SigningHistoryEntry],
                          limitPerApplication: Int = 20) -> [SigningHistoryEntry] {
        var result = entries
        if let index = result.firstIndex(where: { $0.id == entry.id }) {
            result[index] = result[index].seenAgain(at: entry.lastSeen)
        } else {
            result.append(entry)
        }
        let ours = result.filter { $0.bundleIdentifier == entry.bundleIdentifier }
            .sorted { $0.firstSeen < $1.firstSeen }
        guard ours.count > limitPerApplication else { return result.sorted { $0.firstSeen < $1.firstSeen } }
        let dropped = Set(ours.prefix(ours.count - limitPerApplication).map(\.id))
        return result.filter { !dropped.contains($0.id) }.sorted { $0.firstSeen < $1.firstSeen }
    }

    /// What moved across the sightings of one application, in order.
    ///
    /// Deliberately says only what changed. A Team ID change is `notable`, never an accusation:
    /// the honest reading of two facts is that they differ.
    static func observations(_ entries: [SigningHistoryEntry]) -> [SignatureObservation] {
        let ordered = entries.sorted { $0.firstSeen < $1.firstSeen }
        guard ordered.count > 1 else { return [] }
        var result: [SignatureObservation] = []

        func describe(_ entry: SigningHistoryEntry) -> String { entry.version ?? entry.firstSeen.formatted(date: .abbreviated, time: .omitted) }

        for (previous, current) in zip(ordered, ordered.dropFirst()) {
            if previous.teamIdentifier != current.teamIdentifier {
                result.append(.init(tone: .notable, title: "Team identifier changed between sightings",
                                    evidence: "\(describe(previous)) was signed by \(previous.teamIdentifier ?? "no team"); \(describe(current)) by \(current.teamIdentifier ?? "no team"). Vendors do change teams. This is a difference, not a diagnosis."))
            }
            if previous.signatureType != current.signatureType {
                result.append(.init(tone: .information, title: "Distribution channel changed between sightings",
                                    evidence: "\(describe(previous)): \(previous.signatureType.rawValue); \(describe(current)): \(current.signatureType.rawValue)."))
            }
            if previous.signer != current.signer {
                result.append(.init(tone: .information, title: "Signing identity changed between sightings",
                                    evidence: "\(describe(previous)): \(previous.signer ?? "none"); \(describe(current)): \(current.signer ?? "none")."))
            }
        }
        if result.isEmpty {
            result.append(.init(tone: .confirmed, title: "Signing identity steady across \(ordered.count) sightings",
                                evidence: "Every version seen on this Mac was signed by the same identity and team."))
        }
        return result
    }
}
