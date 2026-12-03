import Foundation

@main
struct SmokeCheck {
    static func main() async throws {
        let scanner = ApplicationScanner()
        let discovered = try await scanner.scan()
        print("Discovery: \(discovered.applications.count) apps, \(discovered.issues.count) issues")
        for issue in discovered.issues { print("Discovery issue: \(issue)") }
        for path in CommandLine.arguments.dropFirst() {
            let imported = try await scanner.application(at: URL(fileURLWithPath: path, isDirectory: true))
            let url = imported.url
            let start = Date()
            let report = try AnatomyEngine().inspect(at: url)
            let signature = try SecurityInspector().inspect(at: url)
            print("\(url.lastPathComponent): \(report.fileCount) files, \(report.root.components.count) components, \(report.root.bytes) bytes, \(report.issues.count) issues, \(String(format: "%.3f", Date().timeIntervalSince(start))) s; signature \(signature.presence.rawValue), validation \(signature.validation.rawValue)")
            if let issue = signature.issue { print("  Security: \(issue)") }

            // The deep signature pass, with its nested components, as the inspector runs it.
            let analyzer = CodeSignatureAnalyzer()
            let signatureClock = Date()
            let anatomy = try analyzer.analyze(at: url)
            print("  Signature: \(anatomy.status.rawValue), \(anatomy.signatureType.rawValue), team \(anatomy.teamIdentifier ?? "none"), \(anatomy.certificates.count) certificates, seal \(anatomy.resourceSeal.state.rawValue), ticket \(anatomy.stapledTicket.rawValue), \(String(format: "%.3f", -signatureClock.timeIntervalSinceNow)) s")
            if let directory = anatomy.primaryCodeDirectory {
                print("    Code directory \(directory.versionText), \(directory.hashType), \(directory.pageSizeText), \(directory.codeSlots) code slots, CDHash \(directory.cdHash)")
            }
            print("    Flags: \(anatomy.flags.map(\.constant).joined(separator: ", "))")
            for statement in anatomy.trustSummary { print("    Trust [\(statement.state.rawValue)] \(statement.text)") }
            for observation in anatomy.observations { print("    Observation [\(observation.tone.rawValue)] \(observation.title)") }
            let nestedClock = Date()
            let nested = try analyzer.nestedCode(of: url, teamIdentifier: anatomy.teamIdentifier)
            print("    Nested: \(nested.components.count) components, \(nested.components.count { $0.status.verified }) verify, \(String(format: "%.3f", -nestedClock.timeIntervalSinceNow)) s")
            for component in nested.components.prefix(6) {
                print("      \(component.componentType.rawValue): \(component.path) — \(component.status.rawValue), \(component.relationship.rawValue)")
            }
            if let issue = nested.issue { print("      \(issue)") }
            for issue in report.issues.prefix(8) { print("  Bundle issue: \(issue)") }
            if let executable = report.metadata?.executable {
                let binary = try MachOInspector.details(at: url.appendingPathComponent("Contents/MacOS/\(executable)"))
                print("  Binary: \(binary.support.title), \(ByteCountFormatter.string(fromByteCount: binary.fileSize, countStyle: .file))")
                for slice in binary.slices {
                    let runtime = slice.runtime
                    print("  \(slice.architecture): \(slice.header.fileType.title), \(slice.platform ?? "unknown") \(slice.minimumOS ?? "unknown"), SDK \(slice.sdk ?? "unknown"), \(slice.header.loadCommandCount) load commands")
                    print("    Swift \(runtime.swift.rawValue), Objective-C \(runtime.objectiveC.rawValue); PIE \(slice.security.isPositionIndependent), signature \(slice.security.hasCodeSignature)")
                    print("    \(slice.segments.count) segments, \(slice.segments.reduce(0) { $0 + $1.sections.count }) sections, \(slice.runtimeSearchPaths.count) rpaths")
                    for classification in MachOBinary.Dependency.Classification.ordered {
                        let group = slice.dependencies.filter { $0.classification == classification }
                        guard !group.isEmpty else { continue }
                        print("    \(classification.group): \(group.count)")
                        for dependency in group.prefix(4) {
                            print("      \(dependency.name) [\(dependency.kind.rawValue)] -> \(dependency.resolvedPath ?? "not resolved")")
                        }
                    }
                }
            }

            // Two samples, because a CPU rate cannot be stated from one. The full identity is
            // passed so components running from outside the bundle are discovered too.
            let inspector = ProcessInspector()
            let runtimeIdentity = ApplicationIdentity(
                application: imported, metadata: report.metadata, signature: signature
            ).readingComponentsFromBundle()
            let first = try inspector.snapshot(for: runtimeIdentity, executableName: report.metadata?.executable)
            try await Task.sleep(for: .seconds(1))
            let live = try inspector.snapshot(for: runtimeIdentity, executableName: report.metadata?.executable)
            print("  Live: \(live.processes.count) processes, \(live.totalThreads) threads, \(live.totalResidentBytes) resident bytes")
            for process in live.processes.prefix(8) {
                let cpu = live.cpuPercentage(for: process, since: first).map { String(format: "%.1f%%", $0) } ?? "unknown"
                let confidence = process.ownership.confidence.rawValue
                print("    [\(process.classification.rawValue)] \(process.name) pid \(process.pid), cpu \(cpu), \(confidence) -> \(process.componentLabel)")
            }
            for issue in live.issues { print("    Live issue: \(issue)") }

            let sockets = try NetworkInspector().snapshot(for: live.processes)
            print("  Sockets: \(sockets.connections.count)")
            for connection in sockets.connections.prefix(8) {
                print("    \(connection.processName) \(connection.transport.rawValue)/\(connection.family.rawValue) \(connection.role.rawValue) \(connection.localEndpoint) -> \(connection.remoteEndpoint ?? "none") \(connection.state ?? "stateless")")
            }
            for issue in sockets.issues { print("    Socket issue: \(issue)") }

            let uninstall = try UninstallAnalyzer().analyze(.init(
                identity: .init(application: imported, metadata: report.metadata, signature: signature),
                applicationBytes: report.root.bytes))
            let footprint = uninstall.footprint
            let total = footprint.totalBytes.map(String.init) ?? "unknown"
            print("  Footprint: \(footprint.isLowerBound ? "at least " : "")\(total) bytes across \(uninstall.files.count) items")
            for slice in footprint.slices {
                print("    \(slice.category.rawValue): \(slice.itemCount) items, \(slice.bytes) bytes\(slice.isLowerBound ? " (floor)" : "")")
            }
            if let running = uninstall.running.summary { print("  Running: \(running)") }
            for file in uninstall.files.prefix(14) {
                print("    [\(file.confidence.rawValue)] \(file.category.rawValue) · \(file.name) — \(file.deletionSafety.rawValue)\(file.isShared ? " · shared" : "")\(file.isRunning ? " · running" : "")")
                for piece in file.orderedEvidence {
                    print("        \(piece.weight.isAffirmative ? "+" : "?") \(piece.description) [\(piece.kind.rawValue) · \(piece.source.rawValue)]")
                }
            }
            for issue in uninstall.issues { print("    Related issue: \(issue)") }

            // The unified model, assembled from everything above rather than re-inspected.
            // This is the one check that the six inspectors actually agree about the same
            // application: if they did not, resolution would leave duplicates and the edges
            // between them would point at entities that are not there.
            var inputs = ApplicationAnatomyEngine.Inputs()
            inputs.bundle = await BundleAnalyzer().analyze(report: report, signature: signature)
            inputs.signature = analyzer.merging(anatomy, nested: nested.components, issue: nested.issue)
            inputs.entitlements = try? EntitlementsAnalyzer().inspect(at: url, signature: signature)
            inputs.privacy = try? PrivacyInspector().inspect(at: url, signature: signature)
            inputs.uninstall = uninstall
            inputs.processes = live
            inputs.network = sockets
            if let executable = report.metadata?.executable {
                inputs.machO = try? MachOBundleAnalyzer().analyze(
                    entry: url.appendingPathComponent("Contents/MacOS/\(executable)"),
                    components: report.root.components)
            }
            let anatomyClock = Date()
            let application = ApplicationAnatomyEngine(url: url).assemble(inputs)
            print("  Anatomy: \(application.entities.count) entities, \(application.relationships.count) relationships, \(String(format: "%.3f", -anatomyClock.timeIntervalSinceNow)) s")
            print("    Confidence: \(RelationshipConfidence.allCases.map { "\($0.rawValue) \(application.count(of: $0))" }.joined(separator: ", "))")
            for contribution in application.contributions {
                print("    \(contribution.analyzer.rawValue): \(contribution.state.rawValue) — \(contribution.entityCount) entities, \(contribution.relationshipCount) relationships")
                for issue in contribution.issues.prefix(2) { print("      \(issue)") }
            }
            // Nothing marooned and nothing dangling: every edge has two real ends, and every
            // entity can be explained by a chain back to the application.
            let ids = Set(application.entities.map(\.id))
            let dangling = application.relationships.count { !ids.contains($0.source) || !ids.contains($0.target) }
            let marooned = application.root.map { root in
                application.entities.filter { $0.id != root.id && application.path(from: root.id, to: $0.id) == nil }
            } ?? application.entities
            print("    Integrity: \(dangling) dangling relationships, \(marooned.count) entities not connected to the application")
            // Named rather than counted: "one entity is unexplained" is a number nobody can act
            // on, and the name is usually enough to see which contributor let go of it.
            for entity in marooned.prefix(5) {
                print("      Unconnected: \(entity.type.rawValue) \(entity.title) [\(entity.sources.map(\.rawValue).joined(separator: ", "))]")
            }
            for observation in application.observations.prefix(8) {
                print("    Observation [\(observation.tone.rawValue)] \(observation.title) — \(observation.evidence.prefix(140))")
            }
        }
    }
}
