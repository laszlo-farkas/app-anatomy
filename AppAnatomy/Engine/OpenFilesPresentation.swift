import Foundation

// MARK: - Wording

extension OpenFileAccessMode {
    /// How a descriptor's access reads to a person.
    ///
    /// Always "opened for", never "read" or "wrote". The flags say what the process *asked for*
    /// when it opened the object; whether a single byte moved through the descriptor is not
    /// visible from a descriptor table and is not claimed anywhere in this pane.
    var openedDescription: String {
        switch self {
        case .read: "Opened for reading"
        case .write: "Opened for writing"
        case .readWrite: "Opened for reading and writing"
        }
    }

    /// The short form for a row, where the column heading already says "Access".
    var shortDescription: String { rawValue }
}

extension VnodeKind {
    /// What to call this kind of object in the interface.
    ///
    /// A named socket on the filesystem is a file, and stays here: the network inspector reads
    /// internet sockets, which have no path and are a different thing entirely.
    var displayName: String {
        switch self {
        case .regularFile: "Regular file"
        case .directory: "Folder"
        case .symbolicLink: "Symbolic link"
        case .characterDevice: "Character device"
        case .blockDevice: "Block device"
        case .namedPipe: "Named pipe"
        case .socket: "Unix socket"
        case .unknown: "Unknown"
        }
    }
}

// MARK: - Presentation

/// The open-files pane's arrangement of one snapshot: searched, grouped and ordered.
///
/// This exists so that the decisions a reader actually sees — which group a file lands in, what
/// order the groups come in, which of them start closed, and every sentence the pane puts on
/// screen — can be tested. A SwiftUI view cannot be, and the wording is where this feature is
/// most likely to go wrong: the difference between "opened for writing" and "wrote" is the whole
/// argument of the last five steps, and it is one careless string away from being lost.
///
/// It is a presentation *policy*, and deliberately not part of the domain. `FileRelationship`
/// says where a file is; the order those places appear in, and which of them a person probably
/// wants open first, are judgements about reading a list and change nothing about what is true.
struct OpenFilesPresentation: Sendable {
    /// What the pane is showing, which is four genuinely different situations and not one empty
    /// state with four wordings.
    enum State: Sendable, Equatable {
        /// No sample has completed yet. Nothing is known either way.
        case awaitingFirstSample
        /// Nothing of this application is running, so there was no subject to inspect.
        case notRunning
        /// Every discovered process answered, and none of them held a filesystem object open.
        /// A complete answer, and the only case where the pane may say there are none.
        case nothingObserved
        /// Processes were found and none could be inspected. Not an empty result — an unanswered
        /// question, and the reasons are per process.
        case nothingInspected
        /// There are observations to show.
        case observed
    }

    struct Group: Identifiable, Sendable {
        let relationship: FileRelationship
        let objects: [OpenFileRecord]

        var id: FileRelationship { relationship }
        var title: String { relationship.rawValue }
        var count: Int { objects.count }
        var descriptorCount: Int { objects.reduce(0) { $0 + $1.descriptorCount } }

        /// How the group heading is spoken.
        ///
        /// One sentence rather than the three fragments the heading is drawn from — a name, a
        /// count and a shape. VoiceOver reading "Application Support, 105" as separate elements
        /// tells somebody nothing about what they are 105 of.
        var accessibilityHeading: String {
            "\(title), \(count) filesystem \(count == 1 ? "object" : "objects")"
        }

        /// Whether the group starts closed.
        ///
        /// Two places earn it. A browser holds well over a hundred objects under
        /// `/private/var/folders`, and a system library is open in every process on the Mac —
        /// both are real observations and neither is what somebody opened this pane to read.
        /// They are closed, not hidden: the heading carries the count and one click opens it.
        var isCollapsedByDefault: Bool {
            relationship == .temporary || relationship == .systemResource
        }
    }

    let snapshot: OpenFileSnapshot
    let groups: [Group]
    let state: State
    /// The search that produced this arrangement, so the pane can say when it hid something.
    let searchText: String
    /// Objects matching the search, across every group.
    let matchedObjectCount: Int

    /// The order groups appear in, which is by how likely a reader is to be looking for them
    /// rather than alphabetical. A person's own files first, because an application holding one
    /// open is the most informative thing on the list; the machine's own plumbing last, because
    /// it is open in everything.
    ///
    /// Presentation policy. Nothing in the domain knows or cares about this order.
    static let groupOrder: [FileRelationship] = [
        .userFile, .applicationSupport, .container, .groupContainer, .preferences, .cache,
        .logs, .insideApplicationBundle, .library, .mountedVolume, .localSoftware,
        .temporary, .systemResource, .other, .unknown,
    ]

    init(snapshot: OpenFileSnapshot, hasSampled: Bool, searchText: String = "") {
        self.snapshot = snapshot
        self.searchText = searchText

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching: [OpenFileRecord]
        if query.isEmpty {
            matching = snapshot.objects
        } else {
            // Search each process name and component only once for this snapshot and query.
            // Keep the first reading for an identity, just as snapshot.reading(_:) does.
            var seen: Set<ProcessIdentity> = []
            var matchingProcesses: Set<ProcessIdentity> = []
            for reading in snapshot.readings where seen.insert(reading.process).inserted {
                if reading.processName.localizedCaseInsensitiveContains(query)
                    || reading.component?.localizedCaseInsensitiveContains(query) == true {
                    matchingProcesses.insert(reading.process)
                }
            }
            matching = snapshot.objects.filter { record in
                record.descriptors.contains { matchingProcesses.contains($0.process) }
                    || record.observedPaths.contains { $0.path.localizedCaseInsensitiveContains(query) }
            }
        }
        matchedObjectCount = matching.count

        var byRelationship: [FileRelationship: [OpenFileRecord]] = [:]
        for record in matching {
            byRelationship[Self.group(of: record), default: []].append(record)
        }
        groups = Self.groupOrder.compactMap { relationship in
            guard let objects = byRelationship[relationship], !objects.isEmpty else { return nil }
            return Group(relationship: relationship, objects: objects)
        }

        if !hasSampled {
            state = .awaitingFirstSample
        } else if !snapshot.hasRunningProcesses {
            state = .notRunning
        } else if snapshot.coverage.extent == .none {
            state = .nothingInspected
        } else if snapshot.objects.isEmpty {
            state = .nothingObserved
        } else {
            state = .observed
        }
    }

    /// Which group an object belongs to.
    ///
    /// The relationship of the path it is shown under. An object reached through two names can
    /// be in two places at once, and rather than listing it twice or inventing a rule about
    /// which name counts, it appears once under the name the row displays and its detail shows
    /// every path it was observed at.
    static func group(of record: OpenFileRecord) -> FileRelationship {
        record.observedPaths.first?.relationship ?? .unknown
    }

    /// Whether an object answers the search: any of its paths, or any process holding it.
    static func matches(_ record: OpenFileRecord, query: String,
                        snapshot: OpenFileSnapshot) -> Bool {
        if record.observedPaths.contains(where: { $0.path.localizedCaseInsensitiveContains(query) }) {
            return true
        }
        return record.processes.contains { identity in
            guard let reading = snapshot.reading(identity) else { return false }
            return reading.processName.localizedCaseInsensitiveContains(query)
                || reading.component?.localizedCaseInsensitiveContains(query) == true
        }
    }

    // MARK: What the pane says

    /// The headline, worded so that it describes an observation rather than a property of the
    /// application. "Observed open" and "inspected" are doing real work here: nothing was
    /// measured at an instant, and nothing claims to be everything the application has open.
    var summary: String {
        let objects = snapshot.objectCount
        let processes = snapshot.coverage.inspectedProcessCount
        let objectPhrase = objects == 1 ? "1 filesystem object" : "\(objects) filesystem objects"
        let processPhrase = processes == 1 ? "1 inspected process" : "\(processes) inspected processes"
        return "\(objectPhrase) observed open across \(processPhrase)"
    }

    /// What this inspector answers and what it does not, for this reading.
    ///
    /// The pane shows it because a blank is ambiguous: a reader seeing no mapped files should
    /// be told that App Anatomy does not read them yet, rather than concluding there are none.
    var capability: OpenFileCapability { OpenFileCapability.report(for: snapshot) }

    var objectCount: Int { snapshot.objectCount }
    var descriptorCount: Int { snapshot.descriptorCount }
    var coverage: OpenFileCoverage { snapshot.coverage }

    /// Processes that produced no reading, each still carrying its own reason.
    var absentReadings: [ProcessFileReading] { snapshot.absentReadings }

    /// Sockets are a real part of what these processes hold open and are somebody else's to
    /// describe. Present only when there are some, so the pane never points at an empty pane.
    var socketNotice: String? {
        let count = snapshot.socketDescriptorCount
        guard count > 0 else { return nil }
        return count == 1
            ? "1 network socket descriptor is not listed here."
            : "\(count) network socket descriptors are not listed here."
    }

    var socketDestination: InspectionDestination? {
        snapshot.socketDescriptorCount > 0 ? .network : nil
    }

    /// Ordinary runtime churn, said plainly and without alarm.
    var volatileNotice: String? {
        let count = snapshot.volatileDescriptorCount
        guard count > 0 else { return nil }
        return count == 1
            ? "1 descriptor closed while the snapshot was being read."
            : "\(count) descriptors closed while the snapshot was being read."
    }

    /// Descriptors the kernel described without a path. Not files with unknown names — there is
    /// not enough to call them anything.
    var unnamedNotice: String? {
        let count = snapshot.unnamedDescriptorCount
        guard count > 0 else { return nil }
        return count == 1
            ? "1 filesystem descriptor was observed without a usable path."
            : "\(count) filesystem descriptors were observed without a usable path."
    }

    /// The sentence for each state that has nothing to list.
    var emptyMessage: String? {
        switch state {
        case .awaitingFirstSample, .observed: nil
        case .notRunning:
            "This application is not currently running, so there are no processes to inspect."
        case .nothingObserved:
            "No filesystem object was observed open in the inspected processes."
        case .nothingInspected:
            "None of this application's running processes could be inspected. The reasons are listed below."
        }
    }

    /// Whether the search hid everything there was.
    var isFilteredToNothing: Bool {
        state == .observed && matchedObjectCount == 0
    }

    /// The footnote that keeps a snapshot from reading as a history, shown wherever the list is.
    var samplingExplanation: String {
        "What each process held open when it was read, not a record of everything this application has touched. A file opened and closed between two samples is never seen, and the processes are read one after another rather than all at once."
    }
}

// MARK: - One descriptor, for a detail view

extension OpenFilesPresentation {
    /// One process's hold on one object, as a row in the object's detail.
    ///
    /// Identified by process, descriptor and object together, so a list of these survives a
    /// refresh without rows swapping places — a descriptor number alone is reused within
    /// seconds of being closed.
    struct Holder: Identifiable, Sendable {
        let descriptor: OpenFileDescriptor
        let processName: String
        let component: String?

        var id: String { "\(descriptor.id)\u{1}\(descriptor.object.description)" }
        var processIdentity: ProcessIdentity { descriptor.process }

        /// How this descriptor was opened, or why that could not be established. Never a guess.
        var access: Determination<OpenFileAccessMode> { descriptor.access }
    }

    /// How one object row is spoken.
    ///
    /// A row draws eight or so separate pieces — icon, name, a badge, a size, a path, three
    /// counts and a button. Left alone that is eight accessibility elements per row and well over
    /// a thousand for a large application, which is both unreadable and, at that size, enough to
    /// stop an accessibility walk answering at all. This composes them into the one sentence
    /// somebody would actually want read out, in the order they would want it.
    ///
    /// The wording obeys the same rules as the visible text: a location, never an owner, and an
    /// access mode described as how the descriptor was opened rather than as something done.
    func accessibilityLabel(for record: OpenFileRecord) -> String {
        var parts = [record.name]
        if let relationship = record.observedPaths.first?.relationship {
            parts.append(relationship.rawValue)
        }
        if record.isDeletedButOpen { parts.append("deleted, still open") }
        if record.bundleCorrespondence?.namesADifferentObject == true {
            parts.append("the name inside the bundle leads to a different filesystem object")
        }
        if let bytes = record.sizeBytes, record.kind == .regularFile {
            parts.append(FileSize.string(bytes))
        }
        parts.append(record.processCount == 1 ? "1 process" : "\(record.processCount) processes")
        parts.append(record.descriptorCount == 1
                     ? "1 descriptor" : "\(record.descriptorCount) descriptors")
        let modes = Set(record.descriptors.compactMap(\.access.value))
        if modes.count == 1, let only = modes.first { parts.append(only.openedDescription) }
        else if modes.count > 1 { parts.append("opened for reading and for writing by different processes") }
        if record.observedPaths.count > 1 {
            parts.append("\(record.observedPaths.count) observed paths")
        }
        parts.append(record.displayPath)
        return parts.joined(separator: ", ")
    }

    /// Everybody holding one object open, in a stable order: by process name, then by number,
    /// then by descriptor, so two helpers sharing a name still read predictably.
    func holders(of record: OpenFileRecord) -> [Holder] {
        record.descriptors.map { descriptor in
            let reading = snapshot.reading(descriptor.process)
            return Holder(descriptor: descriptor,
                          processName: reading?.processName ?? "Unknown process",
                          component: reading?.component)
        }
        .sorted {
            if $0.processName != $1.processName {
                return $0.processName.localizedStandardCompare($1.processName) == .orderedAscending
            }
            if $0.descriptor.process.pid != $1.descriptor.process.pid {
                return $0.descriptor.process.pid < $1.descriptor.process.pid
            }
            return $0.descriptor.descriptor < $1.descriptor.descriptor
        }
    }
}
