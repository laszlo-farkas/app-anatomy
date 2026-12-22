import Foundation

/// Builds the Overview from readings the inspectors already took.
///
/// Deterministic and total: the same inputs always produce the same statements, in the same
/// order, and nothing here observes anything. Every input is optional because an Overview is
/// asked for before the slower analyzers have finished, and a band whose inputs are missing is
/// simply absent rather than guessed at.
///
/// Three rules govern every derivation, and the tests hold all three:
///
/// 1. **A statement is never more confident than its weakest input.** Where a statement combines
///    readings it takes the lowest level, because a conclusion cannot be firmer than the
///    shakiest thing it rests on.
/// 2. **A limitation is never dropped.** If an input carries one, the statement carries it too.
/// 3. **Coverage is not confidence.** A coverage statement carries no confidence at all, because
///    "four of five processes" says nothing about how sure anybody is of what those four said.
struct ApplicationOverviewBuilder: Sendable {
    let application: InstalledApplication?
    var downloadedIdentity: AnatomyApplicationIdentity? = nil
    var bundle: BundleAnatomy?
    var signature: CodeSignatureAnatomy?
    var privacy: PrivacyInspection?
    var entitlements: EntitlementsInspection?
    var processes: ProcessSnapshot?
    var openFiles: OpenFileSnapshot?
    /// False until a runtime sample has completed, so "not running" is never claimed early.
    var hasSampledRuntime: Bool = false

    func build() -> ApplicationOverview {
        ApplicationOverview(
            name: downloadedIdentity?.name ?? application?.name ?? "Downloaded app",
            identifier: downloadedIdentity?.bundleIdentifier ?? application?.bundleIdentifier,
            version: downloadedIdentity.map { identity in
                [identity.version, identity.build.map { "(" + $0 + ")" }].compactMap { $0 }.joined(separator: " ")
            } ?? application?.displayVersion,
            path: downloadedIdentity?.path ?? application?.url.path ?? "",
            bands: [answered(identity()), answered(trust()), answered(reach()),
                    answered(makeUp()), answered(rightNow())])
    }

    /// A band with nothing in it says why, rather than not being there.
    ///
    /// The five questions are the Overview's promise, and a band that quietly disappears breaks
    /// it in the worst direction: a missing Reach reads as "it cannot reach anything", a missing
    /// Identity as "there is nothing to say". Both happened before this existed — a reading that
    /// had not arrived yet emptied the band and the band vanished with it.
    private func answered(_ band: OverviewBand) -> OverviewBand {
        guard band.isEmpty else { return band }
        return OverviewBand(band.kind, absence: .unknown(
            because: "Nothing has been read yet that answers this."))
    }

    // MARK: Identity

    /// What this is. The facts somebody needs to know they are looking at the right thing.
    private func identity() -> OverviewBand {
        var statements: [OverviewStatement] = []
        let measured = Confidence.observed("Read from the bundle.", by: .bundle)

        if let kind = bundle?.technologySummary {
            statements.append(OverviewStatement(
                "Built as", value: kind, source: .bundle, confidence: measured,
                limitation: "Read from what the bundle ships, which is how it was built rather than a label it carries.",
                destination: .components, standing: .notable))
        }
        if let architectures = bundle?.architectureSummary, !architectures.isEmpty {
            statements.append(OverviewStatement(
                "Architecture", value: architectures, source: .machO, confidence: measured,
                destination: .components))
        }
        if let size = downloadedIdentity?.bytes ?? application?.sizeInBytes ?? bundle?.totalBytes {
            statements.append(OverviewStatement(
                downloadedIdentity == nil ? "Size on disk" : "Bundle size", value: FileSize.string(size), source: .bundle, confidence: measured,
                destination: .contents))
        }
        if let minimum = bundle?.metadata?.minimumSystemVersion {
            // No destination on purpose: nothing in the app explains a minimum system version
            // any further than this line does, and a link that led nowhere useful would be
            // worse than none.
            statements.append(OverviewStatement(
                "Requires macOS", value: minimum, source: .bundle, confidence: measured))
        }
        return OverviewBand(.identity, statements: statements)
    }

    // MARK: Trust

    /// Who sealed this code, and what macOS says about that seal.
    ///
    /// Deliberately without a verdict. "The signature is valid" and "this application is safe"
    /// are different statements and only the first is one App Anatomy can make — a valid
    /// signature says the code is unmodified since it was signed and names who signed it, which
    /// is not an opinion about what the code does.
    private func trust() -> OverviewBand {
        guard let signature else {
            // Not read *yet* rather than not read at all: the analysis is on its way, and
            // `notImplemented` would say App Anatomy cannot do this, which is untrue.
            return OverviewBand(.trust, absence: .unknown(
                because: downloadedIdentity == nil ? "The code signature has not been read yet." : "Local signing evidence could not be established for this download."))
        }
        var statements: [OverviewStatement] = []

        let signer = signature.teamIdentifier.map { "Team \($0)" }
            ?? signature.signer?.displayName ?? "—"
        statements.append(OverviewStatement(
            signature.signatureType.rawValue, value: signer, source: .codeSignature,
            confidence: signature.signature.confidence,
            limitation: "Who sealed the code and that it is unchanged since. Not a statement about what it does.",
            destination: .security, standing: .notable))

        switch signature.signature {
        case let .known(status, confidence):
            statements.append(OverviewStatement(
                "Seal", value: status.rawValue, source: .codeSignature, confidence: confidence,
                limitation: "Whether the code still matches what was sealed. Nothing follows from it about what the application does.",
                destination: .security))
        case let .absent(absence):
            statements.append(OverviewStatement(
                "Seal", source: .codeSignature, limitation: absence.explanation,
                destination: .security, standing: .absent))
        }

        if downloadedIdentity != nil && signature.distribution == .unknown {
            statements.append(OverviewStatement("Distribution", source: .codeSignature,
                limitation: "Notarization and online policy were not assessed in this local download inspection.",
                destination: .security, standing: .absent))
        } else {
        statements.append(OverviewStatement(
            "Distribution", value: signature.distribution.rawValue, source: .codeSignature,
            confidence: Confidence.observed("Read from the signature.", by: .codeSignature),
            destination: .security))
        }

        statements.append(OverviewStatement(
            "Hardened Runtime", value: signature.hardenedRuntime.rawValue, source: .codeSignature,
            confidence: Confidence.observed("Read from the signing flags.", by: .codeSignature),
            destination: .security))

        let sandboxed = signature.sandbox == .yes
        statements.append(OverviewStatement(
            "App Sandbox", value: signature.sandbox.rawValue, source: .entitlements,
            confidence: Confidence.observed("Read from the signature's entitlements.", by: .entitlements),
            limitation: sandboxed
                ? "Inside the sandbox, what it may reach is what its entitlements allow."
                : "Not sandboxed, so no entitlement governs what it may reach; the permissions macOS asks the person for do.",
            destination: .entitlements, standing: sandboxed ? .plain : .notable))

        return OverviewBand(.trust, statements: statements)
    }

    // MARK: Reach

    /// What it is *able* to get at — never what it was given, and never what it did.
    ///
    /// Three different things live near each other here and the wording keeps them apart. A
    /// capability is what the signature and the bundle make possible. A declaration is the
    /// sentence a developer wrote in Info.plist. A grant is what the person allowed, which macOS
    /// does not publish and this inspector therefore never claims. Activity is what actually
    /// happened, which nothing here watches.
    private func reach() -> OverviewBand {
        guard privacy != nil || entitlements != nil else {
            // A band with nothing to show is hidden, and a hidden Reach band is the one silence
            // a reader would most readily mistake for "it cannot reach anything".
            return OverviewBand(.reach, absence: .unknown(
                because: "Neither the privacy declarations nor the entitlements have been read yet."))
        }
        var statements: [OverviewStatement] = []

        if let privacy {
            let categories = privacy.categories
            let capable = categories.filter { $0.capabilityState == .available }
            let declared = capable.filter { !$0.declarations.isEmpty }
            let confidence = Confidence.observed(
                "Read from the bundle's declarations and the signature's entitlements.", by: .privacy)

            if downloadedIdentity != nil {
                statements.append(OverviewStatement("Privacy declarations", value: "\(privacy.declarations.count)",
                    source: .privacy, confidence: confidence,
                    limitation: "Declared purposes, not grants or observed activity." + (privacy.truncated ? " Component coverage is partial." : ""),
                    destination: .privacy))
                if signature == nil {
                    statements.append(OverviewStatement("Signing capabilities", source: .entitlements,
                        limitation: "Unavailable for this downloaded copy.", destination: .entitlements, standing: .absent))
                }
            }
            if downloadedIdentity == nil || signature != nil {
            statements.append(OverviewStatement(
                "Private-data areas it is able to reach",
                value: "\(capable.count) of \(categories.count)",
                source: .privacy, confidence: confidence,
                limitation: "A capability, not a permission. What macOS has actually granted is not readable by any supported interface, so it is never claimed here.",
                destination: .privacy, standing: capable.isEmpty ? .plain : .notable))

            if !capable.isEmpty {
                statements.append(OverviewStatement(
                    capable.map(\.category.rawValue).sorted().joined(separator: ", "),
                    source: .privacy, destination: .privacy))
                statements.append(OverviewStatement(
                    "Of those, with a stated purpose", value: "\(declared.count)",
                    source: .privacy, confidence: confidence,
                    limitation: "A purpose string is what the developer wrote for the permission prompt, not evidence of use.",
                    destination: .privacy))
            }

            }

            statements.append(OverviewStatement(
                "Private-data use", source: .privacy,
                limitation: "Not monitored. macOS publishes no supported way to observe it, so nothing follows from the silence in either direction.",
                destination: .privacy, standing: .absent))
        }

        if let summary = entitlements?.summary {
            var qualifiers: [String] = []
            if summary.applicationGroups > 0 {
                qualifiers.append("\(summary.applicationGroups) application \(summary.applicationGroups == 1 ? "group" : "groups")")
            }
            if summary.keychainGroups > 0 {
                qualifiers.append("\(summary.keychainGroups) keychain \(summary.keychainGroups == 1 ? "group" : "groups")")
            }
            if summary.temporaryExceptions > 0 {
                qualifiers.append("\(summary.temporaryExceptions) temporary \(summary.temporaryExceptions == 1 ? "exception" : "exceptions")")
            }
            statements.append(OverviewStatement(
                "Entitlements across its components",
                value: "\(summary.totalEntitlements) · \(summary.distinctKeys) distinct",
                source: .entitlements,
                confidence: Confidence.observed("Read from each component's signature.", by: .entitlements),
                // The breakdown is added to the caveat rather than swapped for it. Swapping
                // dropped the sentence that keeps the number honest from Safari and 1Password —
                // the two applications whose numbers most need it.
                limitation: (["An entitlement is a capability the signature carries, not an action."]
                             + (qualifiers.isEmpty ? [] : [qualifiers.joined(separator: " · ")]))
                    .joined(separator: " "),
                destination: .entitlements,
                standing: summary.distinctKeys > 40 ? .notable : .plain))
        }
        return OverviewBand(.reach, statements: statements)
    }

    // MARK: Make-up

    /// What it is built out of.
    private func makeUp() -> OverviewBand {
        guard let bundle else {
            // Not established, and the reason is not guessed at. "Could not be read" would name
            // a cause this builder has no evidence for — and either way it is not "no components".
            return OverviewBand(.makeUp, absence: .unknown(
                because: "The bundle's contents have not been read yet."))
        }
        var statements: [OverviewStatement] = []
        let measured = Confidence.observed("Walked the bundle.", by: .bundle)

        statements.append(OverviewStatement(
            "Components it ships", value: "\(bundle.components.count)",
            source: .bundle, confidence: measured, destination: .components, standing: .notable))

        // Named in full rather than truncated: the mockup cut this line off, and "43 executable
        // · 4 framework · 4 helper application · 1…" hides exactly the unusual component that
        // makes an application worth looking at.
        for line in Self.componentBreakdown(bundle.components) {
            statements.append(OverviewStatement(line, source: .bundle, destination: .components))
        }

        if bundle.fileCount > 0 {
            statements.append(OverviewStatement(
                "Files inside the bundle", value: "\(bundle.fileCount)",
                source: .bundle, confidence: measured, destination: .contents))
        }
        if let summary = entitlements?.summary, summary.components > 0 {
            // "Signed" is doing real work in that sentence. The bundle analyzer counts
            // everything the bundle ships, the entitlements inspector counts only the parts that
            // carry code — so "14 of 25" under "31 components" is two populations, not a
            // contradiction, and the wording has to say which one this is.
            statements.append(OverviewStatement(
                "Signed components carrying their own entitlements",
                value: "\(summary.componentsWithEntitlements) of \(summary.components)",
                source: .entitlements,
                confidence: Confidence.observed("Read each component's signature.", by: .entitlements),
                limitation: "Counted across the code inside the bundle, which is a smaller population than everything the bundle ships.",
                destination: .entitlements))
        }
        return OverviewBand(.makeUp, statements: statements)
    }

    /// Component kinds as whole lines rather than one truncated run.
    ///
    /// Three per line, most common first, so the tail — the single XPC service, the one login
    /// item — survives instead of being cut off by the width of the column.
    static func componentBreakdown(_ components: [BundleComponent]) -> [String] {
        var counts: [String: Int] = [:]
        for component in components { counts[component.type.rawValue, default: 0] += 1 }
        let ordered = counts.sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }
        return stride(from: 0, to: ordered.count, by: 3).map { start in
            ordered[start..<min(start + 3, ordered.count)]
                .map { "\($0.value) \($0.key.lowercased())" }
                .joined(separator: " · ")
        }
    }

    // MARK: Right now

    /// What was observed while inspecting — and nothing about what happened before or after.
    ///
    /// The wording here is the strictest in the app, because every value is a sample. Processes
    /// were *discovered*, objects were *observed open*, descriptors were *held*. None of it says
    /// the application uses, reads, writes or keeps anything, because a descriptor table cannot
    /// show that.
    private func rightNow() -> OverviewBand {
        if downloadedIdentity != nil {
            return OverviewBand(.rightNow, absence: .unavailable(because: "A downloaded application has not been run or monitored. No installed app state was consulted."))
        }
        guard hasSampledRuntime else {
            return OverviewBand(.rightNow, absence: .notMonitored(
                because: "No runtime reading has been taken yet."))
        }
        guard let processes, !processes.processes.isEmpty else {
            // The distinction the whole band exists for: nothing was running, so nothing was
            // measured. These are not zeros.
            return OverviewBand(.rightNow, absence: .notApplicable(
                because: "This application is not running, so there were no processes to inspect. Nothing here was measured as zero."))
        }
        var statements: [OverviewStatement] = []
        let observed = Confidence.observed("Read from the kernel.", by: .runtime)
        let qualifiedSummary = processes.qualifiedSummary
        let qualifiedPhrase = qualifiedSummary.map { "\($0) processes" }

        // The count of processes whose membership is established, with the rest named beside it
        // rather than inside it. Both numbers are the reader's to see: the second is what the
        // Live pane lists, with the evidence for each, and a summary that silently added them
        // would be answering "how much is this application using" with a figure taken partly
        // from processes it only had a reason to look at.
        statements.append(OverviewStatement(
            "Processes discovered", value: "\(processes.confirmedProcesses.count)",
            source: .runtime, confidence: observed,
            limitation: qualifiedSummary.map {
                "Discovered when the sample was taken. A further \($0) — affirmative evidence that stops short of decisive — are listed separately and are not counted here."
            } ?? "Discovered when the sample was taken. A process that started since is not among them.",
            destination: .live, standing: .notable))

        if let qualifiedSummary {
            // No confidence on this one, for the reason coverage carries none: it is a count of
            // a population sorted by evidence grade, and putting a grade beside it would give a
            // reader two levels in one sentence with nothing saying which belongs to what.
            statements.append(OverviewStatement(
                "Processes considered on weaker evidence", value: "\(processes.qualifiedProcesses.count)",
                source: .runtime, confidence: nil,
                limitation: "Counted as \(qualifiedSummary), each with its own evidence. Weaker evidence for membership does not weaken anything observed of these processes — what they held open was observed exactly as firmly as anywhere else.",
                destination: .live, standing: .notable))
        }

        if let openFiles, openFiles.hasRunningProcesses {
            let coverage = openFiles.coverage
            statements.append(OverviewStatement(
                "Filesystem objects observed open", value: "\(openFiles.objectCount)",
                source: .openFiles,
                confidence: Confidence.observed("Read from each process's descriptor table.", by: .openFiles),
                // One object held by two processes is one object, so this count cannot be split
                // into the two populations the way a sum of bytes can — the parts would not add
                // up to it. What it can do is name the population it was read from, which is
                // the thing a reader would otherwise assume.
                limitation: ["What each process held open when it was read — not a record of what the application has used, and not one instant.",
                             qualifiedSummary.map { "Read from every process listed, including the \($0) admitted on weaker evidence." }]
                    .compactMap { $0 }.joined(separator: " "),
                destination: .files, standing: .notable))

            // Coverage carries no confidence. It says how much of the population answered,
            // which is a different question from how sure anybody is of what it said.
            if coverage.extent != .complete {
                statements.append(OverviewStatement(
                    "Processes inspected",
                    value: "\(coverage.inspectedProcessCount) of \(coverage.discoveredProcessCount)",
                    source: .openFiles, confidence: nil,
                    limitation: "Coverage limits what may be concluded about the application as a whole. It does not weaken any observation above.",
                    destination: .files, standing: .notable))
            }
            if openFiles.socketDescriptorCount > 0 {
                statements.append(OverviewStatement(
                    "Network socket descriptors held", value: "\(openFiles.socketDescriptorCount)",
                    source: .openFiles,
                    confidence: Confidence.observed("Counted in the descriptor tables.", by: .openFiles),
                    // Counted over the same processes as the objects above, and it names the
                    // same population for the same reason.
                    limitation: ["Counted here and described in the Network Inspector. A socket is not traffic.",
                                 qualifiedSummary.map { "Counted across every process listed, including the \($0) admitted on weaker evidence." }]
                        .compactMap { $0 }.joined(separator: " "),
                    destination: .network))
            }
            if openFiles.objects.contains(where: \.isDeletedButOpen) {
                let count = openFiles.objects.count(where: \.isDeletedButOpen)
                statements.append(OverviewStatement(
                    "Objects whose last name was removed while open", value: "\(count)",
                    source: .openFiles,
                    confidence: Confidence.observed("Read from the kernel's link count.", by: .openFiles),
                    limitation: "The kernel says the last name is gone while a descriptor keeps the object alive. It does not say which process removed the name.",
                    destination: .files))
            }
        }

        // The figure is what macOS charges the established processes, with whatever qualifies
        // it said in the same breath. A bare sum here was a number nobody could account for:
        // it silently included processes admitted on weaker evidence, and silently counted a
        // process macOS refused to measure as having used nothing.
        let footprint = processes.footprintBytes
        let stated = footprint.stated(qualifiedAs: qualifiedPhrase, format: MemorySize.string)
        if let value = stated.value {
            statements.append(OverviewStatement(
                "Memory footprint", value: value,
                source: .runtime, confidence: observed,
                // The qualification becomes a sentence here rather than a caption, so it is
                // capitalised as one.
                limitation: [stated.qualification.map(\.sentenceCased),
                             "What macOS charges these processes at the moment of the sample."]
                    .compactMap { $0 }.joined(separator: ". "),
                destination: .live))
        } else if footprint.everything.contributors > 0 {
            // Every process was asked and none reported. An absence, and never a zero.
            statements.append(OverviewStatement(
                "Memory footprint", value: Absence.Reason.unknown.rawValue,
                source: .runtime, confidence: nil,
                limitation: "No process reported a footprint, so there is no figure. This is not a measurement of zero.",
                destination: .live, standing: .absent))
        }
        return OverviewBand(.rightNow, statements: statements)
    }
}

// MARK: - Bundle summaries

extension BundleAnatomy {
    /// The architectures the bundle ships, written for a summary line.
    var architectureSummary: String? {
        allArchitectures.isEmpty ? nil : allArchitectures.joined(separator: " · ")
    }

    /// What the bundle is built with, where the runtime analysis recognised something.
    ///
    /// Two at most: an application built on Electron also ships Node, and naming every layer
    /// turns an orienting fact into a list.
    var technologySummary: String? {
        let names = runtimes.map(\.kind.rawValue)
        return names.isEmpty ? nil : names.prefix(2).joined(separator: " · ")
    }
}
