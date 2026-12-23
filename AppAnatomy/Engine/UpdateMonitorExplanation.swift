import Foundation
import FoundationModels

/// The local model only selects a review focus from bounded, evidence-derived
/// facts. All displayed assertions are rendered by the inspector, not by the
/// model. No paths, IDs, version strings, raw descriptions, entitlement
/// values, URLs, tools, or persistent conversation are supplied to inference.
enum UpdateMonitorExplanation {
    @Generable
    enum Focus: String, CaseIterable, Sendable {
        case privacy, capabilities, components, backgroundJobs, signature, coverage
    }

    struct Fact: Equatable, Sendable {
        let focus: Focus
        let text: String
    }
    struct Review: Equatable, Sendable {
        let focus: Focus
        let explanation: String
        let otherFacts: [String]
    }
    struct Input: Equatable, Sendable {
        let facts: [Fact]
        let changes: [Focus]
        fileprivate init(facts: [Fact], changes: [Focus]) {
            self.facts=facts; self.changes=changes
        }
        var eligible: [Focus] { changes.isEmpty ? [.coverage] : changes }
        var prompt: String {
            "Prioritize one available review topic for a Mac user based solely on these verified differences. " +
            "Select one of: " + eligible.map(\.rawValue).joined(separator: ", ") + ".\n" +
            facts.map { "\($0.focus.rawValue): \($0.text)" }.joined(separator:"\n")
        }
        func review(_ focus: Focus) -> Review? {
            guard eligible.contains(focus), let chosen=facts.first(where:{$0.focus==focus}) else{return nil}
            return .init(focus:focus,explanation:chosen.text,
                         otherFacts:facts.filter{$0.focus != focus}.map(\.text))
        }
    }

    static func input(_ change: UpdateMonitorEvidence.Change) -> Input? {
        guard change.localSignature == .valid else{return nil}
        var facts:[Fact]=[], choices:[Focus]=[]
        func add(_ focus:Focus,_ text:String,changed:Bool=false) {
            facts.append(.init(focus:focus,text:text))
            if changed {choices.append(focus)}
        }
        func diff<T>(_ focus:Focus,_ label:String,_ difference:UpdateMonitorEvidence.Difference<T>,
                     detail:(Set<T>)->String={_ in ""}) {
            switch difference {
            case .notComparable:
                add(focus,"\(label): insufficient comparable evidence.")
            case .compared(let added,let removed):
                let changed = !added.isEmpty || !removed.isEmpty
                add(focus,"\(label): \(added.count) added, \(removed.count) removed." + detail(added),changed:changed)
            }
        }
        func categories(_ rows:Set<UpdateMonitorEvidence.PrivacyFact>)->String {
            // Fixed catalog vocabulary only. Never copy a manifest string
            // (including a purported category) into a model prompt.
            let known=PrivacyCategory.allCases.filter { category in rows.contains{$0.category==category.rawValue} }
            return known.isEmpty ? "" : " Added areas: " + known.map(\.rawValue).joined(separator:", ") + "."
        }
        diff(.privacy,"Privacy usage declarations",change.declarations) {
            categories($0) + " A declaration describes possible access, not an actual permission grant."
        }
        diff(.capabilities,"Catalogued root signed capability keys",change.rootCapabilities) {
            categories($0) + " This covers the inspected root architecture only, not granted permissions."
        }
        diff(.components,"Embedded components",change.components)
        diff(.backgroundJobs,"Bundled launchd declarations",change.launchd) { _ in
            " A bundled declaration is not proof of installation or execution."
        }
        let rootText:String
        switch change.rootCodeFingerprint {
        case .changed:rootText="The root signature fingerprint changed. The current observation passed local signature validation."
        case .unchanged:rootText="The root signature fingerprint is unchanged. The current observation passed local signature validation."
        case .notComparable:rootText="Current local signature validation passed; root fingerprints are not comparable."
        }
        let nestedText:String,nestedChanged:Bool
        switch change.nestedCode {
        case .notComparable:
            nestedText=" Nested signature fingerprints are not comparable.";nestedChanged=false
        case .compared(let added,let removed,let changed):
            nestedText=" Independently checked nested code: \(added.count) added, \(removed.count) removed, \(changed.count) changed."
            nestedChanged = !added.isEmpty || !removed.isEmpty || !changed.isEmpty
        }
        add(.signature,rootText+nestedText,changed:change.rootCodeFingerprint == .changed || nestedChanged)
        add(.coverage,"Actual permissions, network activity and complete nested code capabilities were not measured. This comparison is not a malware, notarization or safety verdict.")
        return .init(facts:facts,changes:choices)
    }

    enum Result: Equatable, Sendable {
        case explained(Review), unavailable, rejected, failed, cancelled
    }

    /// The injection point is for the offline test harness. The production
    /// caller below always uses Apple's on-device SystemLanguageModel.
    static func explain(_ input: Input, available: Bool,
                        choose: (String) async throws -> Focus) async -> Result {
        guard available else{return .unavailable}
        guard !Task.isCancelled else{return .cancelled}
        do {
            let focus=try await choose(input.prompt)
            guard !Task.isCancelled else{return .cancelled}
            return input.review(focus).map(Result.explained) ?? .rejected
        } catch is CancellationError {return .cancelled}
        catch {return .failed}
    }

    static var available: Bool { SystemLanguageModel.default.isAvailable }

    static func explain(_ input: Input) async -> Result {
        await explain(input,available:available) { prompt in
            let session=LanguageModelSession(model:SystemLanguageModel.default,tools:[],
                instructions:"You are a local Mac update review assistant. Select only an available review focus. Never infer risk, maliciousness, permissions, network activity, or facts not in the supplied comparison.")
            return try await session.respond(to:prompt,generating:Focus.self).content
        }
    }
}
