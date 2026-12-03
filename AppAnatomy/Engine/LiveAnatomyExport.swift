import Foundation

/// A finished live-inspection session as text, for a bug report, a diff or a script.
///
/// Recording is an explicit act and so is export: nothing here is written anywhere unless
/// somebody asks for it, because the contents are exactly the sort of thing that should not
/// leave a Mac by accident. Executable paths name a person's home directory, and a process list
/// says what somebody was doing at a particular minute.
///
/// What is written is what was observed, with the reasons attached. A process listed as this
/// application's carries the evidence for that claim, so a session that ends up in an issue
/// tracker can be argued with rather than believed.
enum LiveAnatomyExport {
    // MARK: JSON

    /// A flat shape rather than the model's, so the model can change and documents already
    /// written can still be read.
    struct Document: Codable, Sendable {
        struct Session: Codable, Sendable {
            let application: String
            let path: String
            let bundleIdentifier: String?
            let startedAt: Date
            let endedAt: Date?
            let durationSeconds: Double?
            let state: String
        }

        struct Evidence: Codable, Sendable {
            let kind: String
            let detail: String
            let value: String?
            let strength: String
        }

        struct Process: Codable, Sendable {
            let pid: Int32
            let parentPID: Int32
            let name: String
            let executable: String
            let component: String?
            let classification: String
            let confidence: String
            let relationship: String
            let evidence: [Evidence]
            let state: String
            let architecture: String?
            let translated: Bool
            let bundleIdentifier: String?
            let signingIdentifier: String?
            let teamIdentifier: String?
            let user: String?
            let startedAt: Date?
            let cpuSeconds: Double?
            let cpuPercentage: Double?
            let residentBytes: UInt64?
            let physicalFootprintBytes: UInt64?
            let threadCount: Int?
            let diskReadBytes: UInt64?
            let diskWriteBytes: UInt64?
        }

        struct Departed: Codable, Sendable {
            let pid: Int32
            let name: String
            let classification: String
            let executable: String
            let firstSeen: Date
            let lastSeen: Date
            let lifetimeSeconds: Double?
            let lifetimeIsLowerBound: Bool
            let lifecycle: String
        }

        struct Event: Codable, Sendable {
            let timestamp: Date
            let kind: String
            let title: String
            let detail: String?
            let pid: Int32?
        }

        /// One moment of the session.
        ///
        /// Every measurement is `number | null`, and the two are different answers: `0` is a
        /// reading that was taken and came back zero, `null` is a reading macOS would not give.
        /// A consumer plotting these must skip the nulls rather than floor them — a process
        /// whose metrics are refused has not used no memory.
        ///
        /// The nulls are written out rather than left off. Swift would otherwise drop the key,
        /// and a missing key makes a reader guess between "not measured" and "written by a
        /// version that had no such field" — which is the inference this whole document exists
        /// to avoid. `encode(to:)` below is here for that and for nothing else.
        struct Sample: Codable, Sendable {
            let timestamp: Date
            let cpuPercentage: Double?
            let residentBytes: UInt64?
            let physicalFootprintBytes: UInt64?
            let threadCount: Int?
            let processCount: Int

            func encode(to encoder: any Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(timestamp, forKey: .timestamp)
                // `encode` rather than `encodeIfPresent`: the second omits the key for nil.
                try container.encode(cpuPercentage, forKey: .cpuPercentage)
                try container.encode(residentBytes, forKey: .residentBytes)
                try container.encode(physicalFootprintBytes, forKey: .physicalFootprintBytes)
                try container.encode(threadCount, forKey: .threadCount)
                try container.encode(processCount, forKey: .processCount)
            }
        }

        /// The written-down schema, so a document already parsed keeps parsing.
        ///
        /// **`/2` — `samples[].cpuPercentage`, `residentBytes`, `physicalFootprintBytes` and
        /// `threadCount` are `number | null`.** In `/1` the three memory and thread keys were
        /// always a `number`, because a process whose metrics macOS refuses was written into the
        /// document as a zero. That number was manufactured: it said the application used no
        /// memory at a moment when nothing had been measured at all, and no consumer could tell
        /// it from a real zero. The version moves because a reader of `/1` was promised a number
        /// on those keys and now gets `null`, which is a decode it was never asked to handle.
        ///
        /// `cpuPercentage` was already optional in `/1` and already meant "no rate yet", but
        /// Swift omitted its key rather than writing `null`. It is written out here with the
        /// others, so every measurement in the struct says absence the same way.
        let schema = "appanatomy.live-anatomy/2"
        let generatedAt: Date
        let session: Session
        let processes: [Process]
        let departed: [Departed]
        let events: [Event]
        let samples: [Sample]
        let issues: [String]
    }

    static func document(_ recorder: LiveAnatomyRecorder, application: URL,
                         bundleIdentifier: String?, now: Date = Date()) -> Document {
        let snapshot = recorder.current
        return Document(
            generatedAt: now,
            session: Document.Session(
                application: application.lastPathComponent,
                path: application.path,
                bundleIdentifier: bundleIdentifier,
                startedAt: recorder.startedAt ?? now,
                endedAt: recorder.endedAt,
                durationSeconds: recorder.duration(at: now)?.seconds,
                state: recorder.state.rawValue),
            processes: snapshot.processes.map { process in
                Document.Process(
                    pid: process.pid, parentPID: process.parentID, name: process.name,
                    executable: process.executableURL.path, component: process.component,
                    classification: process.classification.rawValue,
                    confidence: process.ownership.confidence.rawValue,
                    relationship: process.ownership.summary,
                    evidence: process.ownership.orderedEvidence.map {
                        Document.Evidence(kind: $0.kind.rawValue, detail: $0.detail,
                                          value: $0.value, strength: $0.strength.rawValue)
                    },
                    state: process.state.rawValue,
                    architecture: process.architecture?.name,
                    translated: process.architecture?.isTranslated ?? false,
                    bundleIdentifier: process.bundleIdentifier,
                    signingIdentifier: process.signingIdentifier,
                    teamIdentifier: process.teamIdentifier,
                    user: process.userName,
                    startedAt: process.identity.startedAt,
                    cpuSeconds: process.metrics.cpuTime?.seconds,
                    cpuPercentage: recorder.cpuPercentage(for: process),
                    residentBytes: process.metrics.residentBytes,
                    physicalFootprintBytes: process.metrics.physicalFootprintBytes,
                    threadCount: process.metrics.threadCount,
                    diskReadBytes: process.metrics.diskReadBytes,
                    diskWriteBytes: process.metrics.diskWriteBytes)
            },
            departed: recorder.recent.map {
                Document.Departed(
                    pid: $0.identity.pid, name: $0.name,
                    classification: $0.classification.rawValue,
                    executable: $0.executableURL.path, firstSeen: $0.firstSeen,
                    lastSeen: $0.lastSeen, lifetimeSeconds: $0.lifetime?.seconds,
                    lifetimeIsLowerBound: $0.isLifetimeBounded, lifecycle: $0.lifecycle.rawValue)
            },
            events: recorder.events.map {
                Document.Event(timestamp: $0.timestamp, kind: $0.kind.rawValue, title: $0.title,
                               detail: $0.detail, pid: $0.process?.pid)
            },
            samples: recorder.history.map {
                Document.Sample(timestamp: $0.timestamp, cpuPercentage: $0.cpuPercentage,
                                residentBytes: $0.residentBytes,
                                physicalFootprintBytes: $0.footprintBytes,
                                threadCount: $0.threadCount, processCount: $0.processCount)
            },
            issues: snapshot.issues)
    }

    static func json(_ recorder: LiveAnatomyRecorder, application: URL,
                     bundleIdentifier: String?, now: Date = Date()) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let document = document(recorder, application: application,
                                bundleIdentifier: bundleIdentifier, now: now)
        guard let data = try? encoder.encode(document),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: Markdown

    static func markdown(_ recorder: LiveAnatomyRecorder, application: URL,
                         bundleIdentifier: String?, now: Date = Date()) -> String {
        var lines: [String] = []
        let time = Date.FormatStyle(date: .omitted, time: .standard)
        lines.append("# Live Anatomy — \(application.lastPathComponent)")
        lines.append("")
        lines.append("- Path: `\(application.path)`")
        if let bundleIdentifier { lines.append("- Bundle identifier: `\(bundleIdentifier)`") }
        lines.append("- State: **\(recorder.state.rawValue)**")
        if let started = recorder.startedAt {
            lines.append("- Session started: \(started.formatted(time))")
        }
        if let duration = recorder.duration(at: now) {
            lines.append("- Session duration: \(LiveAnatomyRecorder.formatted(duration))")
        }
        let aggregate = recorder.aggregate
        lines.append("- Processes: \(aggregate.processCount.confirmed.value) confirmed"
            + (aggregate.qualifiedSummary.map { ", plus \($0)" } ?? ""))
        let qualified = aggregate.qualifiedSummary.map { "\($0) processes" }
        lines.append(reading("CPU", aggregate.cpuPercentage, qualifiedAs: qualified) {
            "\(String(format: "%.1f", $0))% (100% is one core)"
        })
        lines.append(reading("Physical footprint", aggregate.footprintBytes,
                             qualifiedAs: qualified, format: bytes))
        lines.append(reading("Resident memory", aggregate.residentBytes,
                             qualifiedAs: qualified, format: bytes))
        lines.append(reading("Threads", aggregate.threadCount, qualifiedAs: qualified) { "\($0)" })
        lines.append("")

        if !recorder.current.processes.isEmpty {
            lines.append("## Processes")
            lines.append("")
            for process in recorder.current.processes {
                lines.append("### \(process.name) — PID \(process.pid)")
                lines.append("")
                lines.append("- Relationship: \(process.ownership.summary) (\(process.ownership.confidence.rawValue))")
                lines.append("- Classification: \(process.classification.rawValue)")
                lines.append("- Executable: `\(process.executableURL.path)`")
                if let architecture = process.architecture {
                    lines.append("- Architecture: \(architecture.summary)")
                }
                if let rate = recorder.cpuPercentage(for: process) {
                    lines.append("- CPU: \(String(format: "%.1f", rate))%")
                }
                if let footprint = process.metrics.physicalFootprintBytes {
                    lines.append("- Physical footprint: \(bytes(footprint))")
                }
                if let threads = process.metrics.threadCount {
                    lines.append("- Threads: \(threads)")
                }
                lines.append("")
                lines.append("Why this process is related:")
                lines.append("")
                for evidence in process.ownership.orderedEvidence {
                    let mark = evidence.isAffirmative ? "✓" : "!"
                    lines.append("- \(mark) \(evidence.detail)")
                }
                lines.append("")
            }
        }

        if !recorder.recent.isEmpty {
            lines.append("## Processes that ended during the session")
            lines.append("")
            for departed in recorder.recent {
                let lifetime = departed.lifetime.map {
                    " after \(LiveAnatomyRecorder.formatted($0))\(departed.isLifetimeBounded ? " or longer" : "")"
                } ?? ""
                lines.append("- \(departed.name) (PID \(departed.identity.pid), \(departed.classification.rawValue)) \(departed.lifecycle.rawValue.lowercased())\(lifetime)")
            }
            lines.append("")
        }

        if !recorder.events.isEmpty {
            lines.append("## Timeline")
            lines.append("")
            for event in recorder.events {
                let detail = event.detail.map { " — \($0)" } ?? ""
                lines.append("- \(event.timestamp.formatted(time)) \(event.title)\(detail)")
            }
            lines.append("")
        }

        if !recorder.current.issues.isEmpty {
            lines.append("## What this session could not see")
            lines.append("")
            for issue in recorder.current.issues { lines.append("- \(issue)") }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func bytes(_ value: UInt64) -> String {
        MemorySize.string(value)
    }

    /// One summary line, carrying whatever qualifies the figure into the document itself.
    ///
    /// A report that says "Physical footprint: 402,6 MB" where two of three processes reported
    /// nothing has told its reader something false in a file they will still have next month,
    /// which is worse than telling them on a screen they can re-sample.
    private static func reading<Value>(_ label: String, _ total: ProcessTotal<Value>,
                                       qualifiedAs qualified: String?,
                                       format: (Value) -> String) -> String {
        let stated = total.stated(qualifiedAs: qualified, format: format)
        guard let value = stated.value else { return "- \(label): not read" }
        return "- \(label): \(value)" + (stated.qualification.map { " (\($0))" } ?? "")
    }
}
