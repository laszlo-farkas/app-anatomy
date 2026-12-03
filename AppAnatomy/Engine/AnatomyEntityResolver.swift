import Foundation

/// Decides when two analyzers are describing the same thing.
///
/// Six inspectors walk the same application and all of them find Sparkle.framework. The bundle
/// inspector finds it as an embedded component; the Mach-O analyzer finds it as the target of a
/// load command; the signature inspector finds it as nested code with its own team; the
/// entitlements inspector finds it as a component with its own capabilities. Without this the
/// graph would draw four Sparkles and connect none of them, which is the failure mode that
/// makes a relationship graph worthless.
///
/// Resolution matches on identity, never on display name, and it records why each merge was
/// made so a wrong one can be found. The rule that does most of the work is that a canonical
/// path is decisive *in both directions*: two things at different paths are different things,
/// even when they carry the same bundle identifier or the same Mach-O UUID. That is what keeps
/// a framework shipped twice inside one application visible as two copies rather than quietly
/// collapsed into one.
struct AnatomyEntityResolver: Sendable {
    /// Why two contributed entities were treated as one.
    struct Resolution: Sendable, Equatable {
        enum Basis: String, Sendable {
            case canonicalPath = "Canonical path match"
            case componentIdentifier = "Bundle component identifier match"
            case bundleIdentifier = "Bundle identifier match"
            case machOUUID = "Mach-O UUID match"
            case identifier = "Identifier match"
            /// The whole `ProcessIdentity`, start time included. There is deliberately no
            /// basis that merges on the number alone: a PID is not an identity.
            case processIdentity = "Process identity match"
            case filesystemObject = "Filesystem object match"
            /// Nothing but the title, which is what an entity with no identity at all falls
            /// back to. Weak, and named so that it reads as weak.
            case name = "Name match"
        }

        let entity: AnatomyEntity.ID
        let basis: Basis
        let analyzers: [AnatomyAnalyzer]
    }

    private var storage: [AnatomyEntity.ID: AnatomyEntity] = [:]
    /// Insertion order, so a graph built twice from the same inputs comes out the same.
    private var order: [AnatomyEntity.ID] = []
    /// Contributed id to the id it was merged into. Relationships are rewritten through this.
    private var aliases: [AnatomyEntity.ID: AnatomyEntity.ID] = [:]

    private var byPath: [String: AnatomyEntity.ID] = [:]
    private var byComponent: [String: AnatomyEntity.ID] = [:]
    private var byBundleIdentifier: [String: AnatomyEntity.ID] = [:]
    private var byUUID: [String: AnatomyEntity.ID] = [:]
    private var byIdentifier: [String: AnatomyEntity.ID] = [:]
    private var byProcess: [ProcessIdentity: AnatomyEntity.ID] = [:]
    private var byFilesystemObject: [FileObjectIdentity: AnatomyEntity.ID] = [:]

    private(set) var resolutions: [Resolution] = []

    var entities: [AnatomyEntity] { order.compactMap { storage[$0] } }

    var count: Int { order.count }

    func entity(_ id: AnatomyEntity.ID) -> AnatomyEntity? { storage[canonical(id)] }

    /// The id a contributed id ended up as, following merges.
    func canonical(_ id: AnatomyEntity.ID) -> AnatomyEntity.ID {
        var current = id
        var guardRail = 0
        while let next = aliases[current], next != current, guardRail < 16 {
            current = next
            guardRail += 1
        }
        return current
    }

    /// Adds an entity, merging it into an existing one when they are the same thing.
    ///
    /// Returns the id the entity now lives under, which is what callers use to point
    /// relationships at it.
    @discardableResult
    mutating func resolve(_ entity: AnatomyEntity) -> AnatomyEntity.ID {
        if let (existing, basis) = match(entity) {
            let target = canonical(existing)
            if target != entity.id { aliases[entity.id] = target }
            if var held = storage[target] {
                let before = held.sources
                held.merge(entity)
                storage[target] = held
                index(held, as: target)
                if before != held.sources {
                    resolutions.append(Resolution(entity: target, basis: basis, analyzers: held.sources))
                }
            }
            return target
        }
        storage[entity.id] = entity
        order.append(entity.id)
        index(entity, as: entity.id)
        return entity.id
    }

    /// Records what a name was observed to lead to, for an entity that already stands there.
    ///
    /// This is the whole of the static-to-runtime bridge, and it is deliberately this small.
    /// The runtime side of the product identifies a file the way the kernel does, by device and
    /// inode; the static side knows the bundle by path. They are the same file exactly when the
    /// path was resolved during this inspection and led to that object, and this is where the
    /// first half of that sentence is written down. The second half is `byFilesystemObject`,
    /// which already exists and already decides when two runtime observations are one file.
    ///
    /// Three things it does not do, each of which would be a different and worse change:
    ///
    /// - It creates nothing. A name that no entity stands at is not a reason to invent one, and
    ///   inventing one would give a runtime object a path for an identity.
    /// - It overwrites nothing. An entity that already carries an object keeps it, so the first
    ///   observation of a name is the one that counts and a later one cannot quietly move it.
    /// - It says nothing. No attribute, no source, no evidence: an identity field is not a
    ///   claim, and the entity gains a visible fact only if a runtime observation actually
    ///   turns out to be about the same object — at which point the observation brings its own.
    ///
    /// The replacement case falls out rather than being handled. If the name now leads to a
    /// different object than the one a process is holding, *that* object is what gets recorded
    /// here, the held object matches nothing, and the two stay two entities — which is what
    /// they are.
    @discardableResult
    mutating func observed(_ observation: FilesystemIdentityObservation) -> AnatomyEntity.ID? {
        // Only an answer names an object. A name that led nowhere and a question that could not
        // be asked are both silence, and silence about an object is not evidence against it.
        guard case let .identified(object) = observation.outcome else { return nil }
        // The raw path first: every path this is asked about came from the kernel, which
        // reports resolved paths, so the canonical form is almost always the same string and
        // `realpath` is a syscall for nothing. The fallback is there for a caller whose path
        // came from somewhere else.
        let target = byPath[observation.path]
            ?? byPath[URL(fileURLWithPath: observation.path).canonicalPath]
        guard let target, var entity = storage[target] else { return nil }
        guard entity.identity.filesystemObject == nil else { return target }
        entity.identity.filesystemObject = object
        storage[target] = entity
        index(entity, as: target)
        return target
    }

    /// Applies a change to an already-resolved entity. Nothing is created if it is not there.
    mutating func update(_ id: AnatomyEntity.ID, _ change: (inout AnatomyEntity) -> Void) {
        let target = canonical(id)
        guard var entity = storage[target] else { return }
        change(&entity)
        storage[target] = entity
        index(entity, as: target)
    }

    // MARK: Matching

    private func match(_ entity: AnatomyEntity) -> (AnatomyEntity.ID, Resolution.Basis)? {
        // The common case: both descriptions derived the same id, so they are the same thing
        // and the reason is whichever identity produced that id. This used to report
        // `canonicalPath` whatever had actually settled it, which made the resolution log say
        // "canonical path" about processes and filesystem objects that have no path at all.
        if storage[entity.id] != nil { return (entity.id, basis(of: entity.identity)) }

        // A path settles it, both ways: same path is the same thing, and a different path is a
        // different thing however alike the two look otherwise.
        if let path = entity.identity.canonicalPath {
            if let existing = byPath[path] { return (existing, .canonicalPath) }
            return nil
        }
        // Settled both ways, like a path. Two entities are the same execution when their whole
        // identity matches, and two executions that shared a number are two things however
        // much else they have in common.
        if let process = entity.identity.processIdentity, entity.type == .process {
            if let existing = byProcess[process] { return (existing, .processIdentity) }
            return nil
        }
        if let object = entity.identity.filesystemObject {
            if let existing = byFilesystemObject[object] { return (existing, .filesystemObject) }
            return nil
        }
        if let component = entity.identity.componentID, let existing = byComponent[component],
           storage[existing]?.identity.canonicalPath == nil {
            return (existing, .componentIdentifier)
        }
        if let identifier = entity.identity.identifier,
           let existing = byIdentifier[key(entity.type, identifier)] {
            return (existing, .identifier)
        }
        if entity.type.isBundle, let bundleIdentifier = entity.identity.bundleIdentifier,
           let existing = byBundleIdentifier[key(entity.type, bundleIdentifier)] {
            return (existing, .bundleIdentifier)
        }
        if let uuid = entity.identity.machOUUID, let existing = byUUID[uuid] {
            return (existing, .machOUUID)
        }
        return nil
    }

    /// Which identity produced an entity's id, in the order `AnatomyEntity.identifier` uses.
    ///
    /// Kept in step with that function by hand, because the alternative is having it return
    /// both the string and the reason, and no caller but this one wants the reason.
    private func basis(of identity: AnatomyIdentity) -> Resolution.Basis {
        if identity.canonicalPath != nil { return .canonicalPath }
        if identity.processIdentity != nil { return .processIdentity }
        if identity.filesystemObject != nil { return .filesystemObject }
        if identity.identifier != nil { return .identifier }
        if identity.bundleIdentifier != nil { return .bundleIdentifier }
        if identity.machOUUID != nil { return .machOUUID }
        return .name
    }

    private func key(_ type: AnatomyEntityType, _ value: String) -> String {
        "\(type.rawValue)\u{1}\(value)"
    }

    private mutating func index(_ entity: AnatomyEntity, as id: AnatomyEntity.ID) {
        if let path = entity.identity.canonicalPath { byPath[path] = id }
        if let component = entity.identity.componentID, byComponent[component] == nil {
            byComponent[component] = id
        }
        if let bundleIdentifier = entity.identity.bundleIdentifier {
            let key = key(entity.type, bundleIdentifier)
            if byBundleIdentifier[key] == nil { byBundleIdentifier[key] = id }
        }
        if let uuid = entity.identity.machOUUID, byUUID[uuid] == nil { byUUID[uuid] = id }
        if let identifier = entity.identity.identifier {
            let key = key(entity.type, identifier)
            if byIdentifier[key] == nil { byIdentifier[key] = id }
        }
        if let process = entity.identity.processIdentity, entity.type == .process {
            byProcess[process] = id
        }
        if let object = entity.identity.filesystemObject, byFilesystemObject[object] == nil {
            byFilesystemObject[object] = id
        }
    }

    // MARK: Lookup for contributors

    /// The entity already known at a path, if any. Lets a later contributor point at
    /// something an earlier one established without having to describe it again.
    func entity(atPath path: String) -> AnatomyEntity? {
        byPath[path].flatMap { storage[$0] }
    }

    func entity(forComponent componentID: String) -> AnatomyEntity? {
        byComponent[componentID].flatMap { storage[$0] }
    }

    /// Entities whose identity conflicts internally: two analyzers answered the same question
    /// two different ways and both answers were kept.
    var conflicted: [AnatomyEntity] {
        entities.filter { !$0.conflicts.isEmpty }
    }
}
