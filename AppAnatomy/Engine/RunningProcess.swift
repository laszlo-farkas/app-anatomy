import Foundation

// MARK: - Identity

/// Which process this is, in a way that survives the kernel reusing a number.
///
/// A PID is not an identity. macOS hands numbers back out, and a monitor that keyed on the
/// number alone would quietly carry one process's CPU history into another's, or report a
/// helper as "still running" when what is running is something else that inherited its slot.
/// The start time is what separates them: two processes can share a number over a session,
/// never a number *and* the moment the kernel created them.
///
/// Where the start time cannot be read the identity falls back to the number alone. That is
/// stated rather than hidden, because it is exactly the case where a reused PID could be
/// mistaken for a survivor, and `isStable` lets a caller say so.
struct ProcessIdentity: Hashable, Sendable, Codable, CustomStringConvertible {
    let pid: pid_t
    /// When the kernel created the process, to microsecond resolution as reported.
    let startedAt: Date?

    init(pid: pid_t, startedAt: Date? = nil) {
        self.pid = pid
        self.startedAt = startedAt
    }

    /// False when the start time could not be read, so a reused number cannot be ruled out.
    var isStable: Bool { startedAt != nil }

    /// The identity as one deterministic string, for anything that needs to key on it.
    ///
    /// Microseconds, because that is the resolution the kernel reports and rounding to the
    /// second would put two short-lived executions back under one name. Where the start time
    /// could not be read the token says so rather than pretending the number is enough — the
    /// same admission `isStable` makes, in a form a key can carry.
    var token: String {
        guard let startedAt else { return "\(pid)@unknown" }
        return "\(pid)@\(Int64((startedAt.timeIntervalSince1970 * 1_000_000).rounded()))"
    }

    var description: String { "PID \(pid)" }
}

// MARK: - State

/// What the kernel says the process is doing, as opposed to what it is for.
enum ProcessState: String, Sendable, Codable, CaseIterable {
    case starting = "Starting"
    case running = "Running"
    case sleeping = "Sleeping"
    case stopped = "Stopped"
    case zombie = "Zombie"
    /// The process has entered `exit()` and has not finished leaving.
    case exiting = "Exiting"
    case unknown = "Unknown"

    var symbol: String {
        switch self {
        case .starting: "circle.dotted"
        case .running: "play.circle"
        case .sleeping: "moon.zzz"
        case .stopped: "pause.circle"
        case .zombie, .exiting: "xmark.circle"
        case .unknown: "questionmark.circle"
        }
    }

    /// Whether the process is still doing work, for the states worth distinguishing in a total.
    var isLive: Bool {
        switch self {
        case .starting, .running, .sleeping, .stopped: true
        case .zombie, .exiting, .unknown: false
        }
    }
}

// MARK: - Architecture

/// Which instruction set the process is executing, and whether macOS is translating it.
///
/// The translated flag comes from the kernel and is a fact. The architecture name usually does
/// not: no public interface reports the CPU type of another process, so where the flag says
/// "not translated" the name is read from the slices its executable actually ships and the
/// host's own architecture. `isInferred` marks that difference rather than papering over it —
/// an inferred `arm64` beside a binary that also ships `arm64e` is a reasonable reading, not an
/// observation.
struct ProcessArchitecture: Sendable, Equatable, Codable {
    let name: String
    /// Set when the kernel reports the process as running under Rosetta 2.
    let isTranslated: Bool
    /// Set when the name was derived from the executable's slices rather than observed.
    let isInferred: Bool

    init(name: String, isTranslated: Bool, isInferred: Bool) {
        self.name = name
        self.isTranslated = isTranslated
        self.isInferred = isInferred
    }

    var summary: String { isTranslated ? "\(name) · Translated with Rosetta 2" : name }

    /// The architecture a translated process is really executing, from the slices available.
    ///
    /// Rosetta 2 translates Intel code only, so a translated process on Apple Silicon is an
    /// `x86_64` one whatever else the file contains.
    static func resolve(slices: [String], isTranslated: Bool, host: String) -> ProcessArchitecture? {
        if isTranslated {
            let name = slices.first { $0 == "x86_64" } ?? "x86_64"
            return ProcessArchitecture(name: name, isTranslated: true,
                                       isInferred: !slices.contains("x86_64"))
        }
        guard !slices.isEmpty else { return nil }
        if slices.count == 1 {
            return ProcessArchitecture(name: slices[0], isTranslated: false, isInferred: false)
        }
        // A universal file runs its host slice. Where the host name itself appears, that is
        // the one; otherwise the closest family member, which is a reading rather than a fact.
        if let exact = slices.first(where: { $0 == host }) {
            return ProcessArchitecture(name: exact, isTranslated: false, isInferred: false)
        }
        let family = host.hasPrefix("arm64") ? "arm64" : "x86_64"
        let candidate = slices.first { $0.hasPrefix(family) } ?? slices[0]
        return ProcessArchitecture(name: candidate, isTranslated: false, isInferred: true)
    }
}

// MARK: - Metrics

/// One reading of what a process is consuming.
///
/// Memory is reported under two names on purpose. `residentBytes` is the pages the process has
/// in physical memory now; `physicalFootprintBytes` is what macOS itself charges it, including
/// its compressed pages and its share of its IOKit allocations, and is the number Activity
/// Monitor shows as "Memory". They differ, often by a lot, and a single unlabelled "RAM" figure
/// would be a claim neither of them makes.
///
/// `cpuTime` is accumulated processor time since launch, not a rate. A rate needs two readings
/// and a clock, which is `ProcessSnapshot.cpuPercentage(for:since:)`.
struct ProcessMetrics: Sendable, Equatable, Codable {
    var cpuTime: Duration?
    var residentBytes: UInt64?
    var physicalFootprintBytes: UInt64?
    var threadCount: Int?
    var diskReadBytes: UInt64?
    var diskWriteBytes: UInt64?

    static let unavailable = ProcessMetrics()

    init(cpuTime: Duration? = nil, residentBytes: UInt64? = nil,
         physicalFootprintBytes: UInt64? = nil, threadCount: Int? = nil,
         diskReadBytes: UInt64? = nil, diskWriteBytes: UInt64? = nil) {
        self.cpuTime = cpuTime
        self.residentBytes = residentBytes
        self.physicalFootprintBytes = physicalFootprintBytes
        self.threadCount = threadCount
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
    }

    /// Whether nothing at all could be read, which is a different answer from a zero.
    var isEmpty: Bool {
        cpuTime == nil && residentBytes == nil && physicalFootprintBytes == nil
            && threadCount == nil && diskReadBytes == nil && diskWriteBytes == nil
    }
}

// MARK: - Process

/// A live process observed to belong to one application, with the reason it is claimed.
///
/// `component` is the bundle-relative node identifier of the executable the process was
/// launched from, which is the join between static anatomy and live behaviour. It is `nil` for
/// a process running from outside the bundle — a privileged helper in
/// `/Library/PrivilegedHelperTools`, an updater under Application Support — which is precisely
/// where `ownership` has to carry the argument instead.
struct RunningProcess: Identifiable, Sendable {
    let identity: ProcessIdentity
    let parentID: pid_t
    let name: String
    let executableURL: URL
    /// The path inside the inspected bundle, when the executable is inside it.
    let component: String?
    let classification: ProcessClassification
    /// Why App Anatomy believes this process belongs to the application.
    let ownership: ProcessOwnership
    let state: ProcessState
    let architecture: ProcessArchitecture?
    /// The bundle identifier of the enclosing bundle, where the executable has one.
    let bundleIdentifier: String?
    let signingIdentifier: String?
    let teamIdentifier: String?
    let uid: uid_t?
    let userName: String?
    let metrics: ProcessMetrics

    init(identity: ProcessIdentity, parentID: pid_t, name: String, executableURL: URL,
         component: String? = nil, classification: ProcessClassification = .unknown,
         ownership: ProcessOwnership = .unexplained, state: ProcessState = .unknown,
         architecture: ProcessArchitecture? = nil, bundleIdentifier: String? = nil,
         signingIdentifier: String? = nil, teamIdentifier: String? = nil,
         uid: uid_t? = nil, userName: String? = nil, metrics: ProcessMetrics = .unavailable) {
        self.identity = identity
        self.parentID = parentID
        self.name = name
        self.executableURL = executableURL
        self.component = component
        self.classification = classification
        self.ownership = ownership
        self.state = state
        self.architecture = architecture
        self.bundleIdentifier = bundleIdentifier
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
        self.uid = uid
        self.userName = userName
        self.metrics = metrics
    }

    var id: ProcessIdentity { identity }
    var pid: pid_t { identity.pid }
    var startDate: Date? { identity.startedAt }

    var cpuTime: Duration? { metrics.cpuTime }
    var residentBytes: UInt64? { metrics.residentBytes }
    var threadCount: Int? { metrics.threadCount }

    /// How long the process has been alive at a given moment, when its start time is known.
    func uptime(at moment: Date) -> Duration? {
        guard let start = identity.startedAt, moment > start else { return nil }
        return .seconds(moment.timeIntervalSince(start))
    }

    /// The executable's path relative to the bundle, or its last component when outside it.
    var componentLabel: String { component ?? executableURL.lastPathComponent }
}

// MARK: - Aggregation

/// A measurement added up across processes, with the contributors that reported nothing.
///
/// This exists to make, for a sum, the mistake `Determination` already makes unwriteable for a
/// single reading. A process whose footprint macOS will not report has not used zero bytes, and
/// `total += metrics.physicalFootprintBytes ?? 0` says that it has: what comes out is a lower
/// bound wearing the clothes of a total, and nothing downstream can tell the two apart. So the
/// sum travels with the number of processes that answered and the number that did not, and a
/// caller that wants to present it as a total has to consult `isComplete` to earn the word.
///
/// Deliberately not a `Determination`, and the difference is the whole point. A determination
/// answers one question about one subject: it is either known, or absent with a reason. A sum
/// over three processes where one answered is neither — that one reading is real and the number
/// it gives is genuinely useful, it simply is not everything. How much of a population answered
/// is a coverage statement, which is why it is counted here and never graded: nothing about the
/// two silent processes makes the third's reading any less certain.
struct MeasuredSum<Value: AdditiveArithmetic & Sendable>: Sendable, Equatable {
    /// The readings that were taken, added up. A subtotal whenever `unmeasured` is not zero.
    let value: Value
    /// Processes that reported this measurement, including any that reported a real zero.
    let measured: Int
    /// Processes that were asked and reported nothing. Never folded into `value` as a zero.
    let unmeasured: Int

    init(value: Value, measured: Int, unmeasured: Int) {
        self.value = value
        self.measured = measured
        self.unmeasured = unmeasured
    }

    static var none: MeasuredSum { MeasuredSum(value: .zero, measured: 0, unmeasured: 0) }

    /// Every process that was asked, whether or not it answered.
    var contributors: Int { measured + unmeasured }

    /// Whether every process that was asked answered, which is what licenses the word "total".
    var isComplete: Bool { unmeasured == 0 }

    /// Whether nothing was read at all. `value` is then `.zero` because nothing was added to
    /// it, which is an absence and must never be shown as a measurement of zero.
    var isUnmeasured: Bool { measured == 0 }

    /// The reading a caller may show as a number, or `nil` when nothing was measured.
    ///
    /// The one accessor that hands out the value, so a surface cannot reach the zero that
    /// stands for "nothing was added" without having asked whether anything was.
    var reading: Value? { isUnmeasured ? nil : value }

    /// The sum as a reader meets it: the figure to show, and what has to be read with it.
    ///
    /// For a population that is not split by ownership — one row of a breakdown, where the
    /// split is carried by the row's own count — this is the whole statement. There is no
    /// figure at all when nothing answered, because the alternative is drawing the zero that
    /// nothing was added to.
    func stated(format: (Value) -> String) -> (value: String?, qualification: String?) {
        guard !isUnmeasured else { return (nil, "no process reported this") }
        return (format(value), isComplete
                ? nil : "measured across \(measured) of \(contributors) processes")
    }

    /// The two sums as one, keeping both populations.
    static func + (lhs: MeasuredSum, rhs: MeasuredSum) -> MeasuredSum {
        MeasuredSum(value: lhs.value + rhs.value, measured: lhs.measured + rhs.measured,
                    unmeasured: lhs.unmeasured + rhs.unmeasured)
    }
}

/// One application-level number, added up separately over the processes whose membership of the
/// application is established and the processes admitted on weaker evidence.
///
/// Ownership is graded per process, from evidence, and the grade is the honest part of the
/// model: a process signed under this application's own identifier is `confirmed`, and one
/// placed here only by a shared development team is `possible`, because a team identifies a
/// vendor rather than an application. An aggregate that reduces `processes` to one list
/// publishes the second as if it were the first — the number stops being "what this application
/// is using" and becomes "what everything considered is using", with nothing on screen saying
/// which.
///
/// The parts are kept apart rather than one of them being dropped. A process admitted on weaker
/// evidence may well belong — an updater launchd keeps alive is a real component — and hiding it
/// would trade one false impression for another. What it may not do is arrive inside a headline
/// as though its membership were settled.
///
/// No arithmetic is done on confidence here and none is possible: there is no combined grade, no
/// weighting and no percentage, because `RelationshipConfidence` describes what the evidence
/// supports and is not a probability to average. Two sums, each true of its own population.
struct ProcessTotal<Value: AdditiveArithmetic & Sendable>: Sendable, Equatable {
    /// Summed over processes whose membership is established by a decisive observation.
    let confirmed: MeasuredSum<Value>
    /// Summed over processes with affirmative evidence that stops short of decisive.
    let qualified: MeasuredSum<Value>

    init(confirmed: MeasuredSum<Value>, qualified: MeasuredSum<Value>) {
        self.confirmed = confirmed
        self.qualified = qualified
    }

    static var none: ProcessTotal { ProcessTotal(confirmed: .none, qualified: .none) }

    /// Both populations added together.
    ///
    /// Available because some questions really are about everything that was looked at, and
    /// named so that asking for it is a decision rather than the default a plain `reduce`
    /// makes silently. A surface that shows this and nothing else is back where it started.
    var everything: MeasuredSum<Value> { confirmed + qualified }

    /// Whether any process was admitted on weaker evidence, which is what decides whether a
    /// summary has to say anything about ownership at all. The ordinary application has none,
    /// and its summary stays a single number.
    var hasQualified: Bool { qualified.contributors > 0 }

    /// The total as a reader meets it: the figure to show, and whatever has to be read with it.
    ///
    /// Written once here rather than at each surface, so the Live pane, the Overview and an
    /// exported document cannot word the same qualification three ways — the discipline
    /// `Absence.explanation` already keeps for a missing answer, applied to a partial one.
    ///
    /// The figure is the established population's, because that is the number that means "this
    /// application". Up to two clauses follow it and only when they are true:
    ///
    /// - what the qualified processes add, kept as its own figure rather than folded in;
    /// - how many of the processes asked actually answered, when some did not.
    ///
    /// An application whose processes are all established and all readable — which is most of
    /// them — gets a bare number and no clause at all. The qualification is the exception
    /// earning its words, not a badge on every figure.
    func stated(qualifiedAs qualified: String?,
                format: (Value) -> String) -> (value: String?, qualification: String?) {
        var clauses: [String] = []
        if let qualified, self.qualified.measured > 0 {
            clauses.append("+\(format(self.qualified.value)) from \(qualified)")
        }
        if let coverage = everything.stated(format: format).qualification {
            clauses.append(coverage)
        }
        return (confirmed.reading.map(format), clauses.isEmpty ? nil : clauses.joined(separator: " · "))
    }
}

extension String {
    /// The same words as the opening of a sentence.
    ///
    /// A qualification reads as a caption under a figure — "measured across 1 of 3 processes" —
    /// and as a sentence beside one. One wording, punctuated for where it lands, rather than
    /// two wordings that can drift apart.
    var sentenceCased: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

// MARK: - Snapshot

/// One sampling of the processes belonging to an application.
///
/// Two snapshots are required to state a CPU percentage; a single snapshot only carries
/// accumulated CPU time. `issues` records what could not be examined, and `restrictedCount`
/// separates "there was nothing" from "the kernel would not say", which are different answers.
struct ProcessSnapshot: Sendable {
    let processes: [RunningProcess]
    let capturedAt: Date
    let issues: [String]
    /// Processes that exist but whose details this user may not read.
    let restrictedCount: Int

    init(processes: [RunningProcess], capturedAt: Date, issues: [String] = [],
         restrictedCount: Int = 0) {
        self.processes = processes
        self.capturedAt = capturedAt
        self.issues = issues
        self.restrictedCount = restrictedCount
    }

    static let empty = ProcessSnapshot(processes: [], capturedAt: .distantPast)

    var isEmpty: Bool { processes.isEmpty }

    /// The process running the executable the bundle declares as its own.
    var mainProcess: RunningProcess? { processes.first { $0.classification == .main } }

    /// Processes that keep running with no main application process, which is the question
    /// "I closed the app — what is still going?" asked of the data rather than of the user.
    var backgroundProcesses: [RunningProcess] {
        mainProcess == nil ? processes : []
    }

    // MARK: Membership

    /// Processes whose membership of this application is established by a decisive observation
    /// — running from inside the bundle, or signed under an identifier only this application
    /// can sign under.
    var confirmedProcesses: [RunningProcess] {
        processes.filter { $0.ownership.confidence == .confirmed }
    }

    /// Processes with affirmative evidence for membership that stops short of decisive.
    ///
    /// Listed, not discarded: the evidence is real and a reader can see all of it per process.
    /// They are separated here so that no number derived from them can present them as settled.
    var qualifiedProcesses: [RunningProcess] {
        processes.filter { $0.ownership.confidence != .confirmed }
    }

    /// How the qualified processes are named in one phrase, or `nil` when there are none.
    ///
    /// Where they all carry the same grade the phrase says which, because that is the more
    /// useful sentence and every real application measured had a uniform set. Where the grades
    /// differ they are left unnamed rather than collapsed into one: there is no average of
    /// `likely` and `possible`, and inventing a word for the mixture would be inventing a
    /// grade the evidence never produced.
    var qualifiedSummary: String? {
        let qualified = qualifiedProcesses
        guard !qualified.isEmpty else { return nil }
        let grades = Set(qualified.map(\.ownership.confidence))
        guard let only = grades.count == 1 ? grades.first : nil else {
            return "\(qualified.count) on weaker evidence"
        }
        return "\(qualified.count) \(only.rawValue.lowercased())"
    }

    // MARK: Totals

    /// One measurement summed over each population, keeping the processes that did not report.
    ///
    /// The single place an application-level number is derived from per-process readings, so
    /// that the two things a plain `reduce` throws away — whose processes these are, and which
    /// of them answered — are thrown away nowhere.
    func total<Value: AdditiveArithmetic & Sendable>(
        _ measurement: (ProcessMetrics) -> Value?
    ) -> ProcessTotal<Value> {
        func sum(_ group: [RunningProcess]) -> MeasuredSum<Value> {
            var value = Value.zero
            var measured = 0, unmeasured = 0
            for process in group {
                if let reading = measurement(process.metrics) {
                    value += reading
                    measured += 1
                } else {
                    unmeasured += 1
                }
            }
            return MeasuredSum(value: value, measured: measured, unmeasured: unmeasured)
        }
        return ProcessTotal(confirmed: sum(confirmedProcesses), qualified: sum(qualifiedProcesses))
    }

    var residentBytes: ProcessTotal<UInt64> { total(\.residentBytes) }

    var footprintBytes: ProcessTotal<UInt64> { total(\.physicalFootprintBytes) }

    var threads: ProcessTotal<Int> { total(\.threadCount) }

    var diskReadBytes: ProcessTotal<UInt64> { total(\.diskReadBytes) }

    var diskWriteBytes: ProcessTotal<UInt64> { total(\.diskWriteBytes) }

    /// How many processes were discovered, by whether their membership is established.
    ///
    /// Counted as a measurement of every process rather than of a metric, because a process
    /// that was discovered was discovered: there is no unreadable case here, and the count is
    /// always complete over the population it names.
    var processCount: ProcessTotal<Int> {
        ProcessTotal(
            confirmed: MeasuredSum(value: confirmedProcesses.count,
                                   measured: confirmedProcesses.count, unmeasured: 0),
            qualified: MeasuredSum(value: qualifiedProcesses.count,
                                   measured: qualifiedProcesses.count, unmeasured: 0))
    }

    func process(_ identity: ProcessIdentity) -> RunningProcess? {
        processes.first { $0.identity == identity }
    }

    /// CPU percentage of one process between this snapshot and an earlier one.
    ///
    /// Both readings are looked up by process *identity* rather than by number, so a PID the
    /// kernel handed to something else between the two samples yields no rate instead of a
    /// fictional one. Returns `nil` when the process is absent from either sample, when either
    /// lacks CPU time, or when the elapsed wall time is too short to divide by. A value above
    /// 100 is real: the process used more than one core over the interval.
    func cpuPercentage(for process: RunningProcess, since previous: ProcessSnapshot) -> Double? {
        guard let current = self.process(process.identity)?.metrics.cpuTime,
              let earlier = previous.process(process.identity)?.metrics.cpuTime
        else { return nil }
        let elapsed = capturedAt.timeIntervalSince(previous.capturedAt)
        guard elapsed >= 0.1 else { return nil }
        let delta = (current - earlier).seconds
        guard delta >= 0 else { return nil }
        return delta / elapsed * 100
    }

    /// The application's CPU, summed over each population.
    ///
    /// Percentages of different processes are added, so on a multi-core Mac the figure can
    /// exceed 100: four helpers each using a whole core is 400%, and rounding that down to
    /// 100 would hide the very thing the number is for.
    ///
    /// A process yields no rate until it has been seen in two samples, and one that yields none
    /// is counted as unmeasured rather than as idle — the first sample of a session would
    /// otherwise report a busy application at 0%.
    func cpuPercentage(since previous: ProcessSnapshot) -> ProcessTotal<Double> {
        func sum(_ group: [RunningProcess]) -> MeasuredSum<Double> {
            var value = 0.0
            var measured = 0, unmeasured = 0
            for process in group {
                if let rate = cpuPercentage(for: process, since: previous) {
                    value += rate
                    measured += 1
                } else {
                    unmeasured += 1
                }
            }
            return MeasuredSum(value: value, measured: measured, unmeasured: unmeasured)
        }
        return ProcessTotal(confirmed: sum(confirmedProcesses), qualified: sum(qualifiedProcesses))
    }

    /// CPU and memory grouped by what each process is, so "which part of this app is busy?"
    /// has an answer that is not a list of twenty rows.
    ///
    /// A row is a classification, and a classification does not settle ownership: an updater
    /// shipped inside the bundle and an updater found under Caches are both updaters, and only
    /// the first is `confirmed`. So each row carries its own split as well as its own readings,
    /// and a row nobody could measure carries no number at all.
    func breakdown(since previous: ProcessSnapshot) -> [ClassBreakdown] {
        var order: [ProcessClassification] = []
        var grouped: [ProcessClassification: [RunningProcess]] = [:]
        for process in processes {
            if grouped[process.classification] == nil { order.append(process.classification) }
            grouped[process.classification, default: []].append(process)
        }
        return order
            .map { classification in
                let group = ProcessSnapshot(processes: grouped[classification] ?? [],
                                            capturedAt: capturedAt)
                return ClassBreakdown(
                    classification: classification,
                    processCount: group.processCount,
                    cpuPercentage: group.cpuPercentage(since: previous),
                    residentBytes: group.residentBytes,
                    footprintBytes: group.footprintBytes)
            }
            .sorted { $0.classification.rank < $1.classification.rank }
    }

    struct ClassBreakdown: Identifiable, Sendable {
        let classification: ProcessClassification
        let processCount: ProcessTotal<Int>
        let cpuPercentage: ProcessTotal<Double>
        let residentBytes: ProcessTotal<UInt64>
        let footprintBytes: ProcessTotal<UInt64>

        var id: String { classification.rawValue }

        /// Every process in this row, however its membership is graded.
        var count: Int { processCount.everything.value }
    }

    // MARK: Hierarchy

    /// The processes as a tree, by the parentage the kernel reports.
    ///
    /// Only parentage *within the application* forms the tree. A helper whose parent is
    /// `launchd` is a root here, because drawing it under launchd would invite the reader to
    /// conclude the application spawned the system, and hiding the fact that it was not
    /// spawned by the app would be worse still.
    func tree() -> [ProcessTreeNode] {
        let byPID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        var children: [pid_t: [RunningProcess]] = [:]
        var roots: [RunningProcess] = []
        for process in processes {
            if process.parentID != process.pid, byPID[process.parentID] != nil {
                children[process.parentID, default: []].append(process)
            } else {
                roots.append(process)
            }
        }
        // A parent cycle cannot happen through real PPIDs, but a bounded descent costs
        // nothing and a hung view would cost everything.
        func node(_ process: RunningProcess, depth: Int) -> ProcessTreeNode {
            ProcessTreeNode(
                process: process,
                children: depth >= 8 ? [] : (children[process.pid] ?? []).map { node($0, depth: depth + 1) })
        }
        return roots.map { node($0, depth: 0) }
    }
}

/// One process and the processes it spawned, for the hierarchy.
struct ProcessTreeNode: Identifiable, Sendable {
    let process: RunningProcess
    let children: [ProcessTreeNode]

    var id: ProcessIdentity { process.identity }

    /// This node and everything under it, depth first.
    var flattened: [RunningProcess] {
        [process] + children.flatMap(\.flattened)
    }

    /// This node and its descendants with their depth, for a list that draws a tree.
    func rows(depth: Int = 0) -> [ProcessTreeRow] {
        [ProcessTreeRow(process: process, depth: depth)]
            + children.flatMap { $0.rows(depth: depth + 1) }
    }
}

/// One line of the process hierarchy: a process and how far in it sits.
struct ProcessTreeRow: Identifiable, Sendable {
    let process: RunningProcess
    let depth: Int

    var id: ProcessIdentity { process.identity }
}

extension ProcessSnapshot {
    /// The hierarchy flattened into rows, in the order they are drawn.
    func treeRows() -> [ProcessTreeRow] { tree().flatMap { $0.rows() } }
}

extension Duration {
    /// Seconds as a fraction, for rate math and display. Not exact for very large values.
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
