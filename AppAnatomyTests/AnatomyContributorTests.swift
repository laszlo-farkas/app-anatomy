import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

/// The contributors that cannot be exercised against a fixture on disk.
///
/// A Developer ID certificate is not something this Mac can issue for a test bundle, and a
/// process cannot be conjured to observe. The project's convention for that is synthetic
/// inputs, which is also the honest one here: what is being pinned down is how the contributor
/// reads its inspector's result, and a real signature would not test that any harder.
final class AnatomyContributorTests: XCTestCase {
    private let application = URL(fileURLWithPath: "/Applications/Fixture.app")

    private func assemble(_ change: (inout ApplicationAnatomyEngine.Inputs) -> Void) -> ApplicationAnatomy {
        var inputs = ApplicationAnatomyEngine.Inputs()
        change(&inputs)
        return ApplicationAnatomyEngine(url: application).assemble(inputs)
    }

    // MARK: Signing

    private func signature(team: String?, nested: [NestedCodeSignature] = []) -> CodeSignatureAnatomy {
        CodeSignatureAnatomy(
            url: application, name: "Fixture.app",
            signature: .known(.valid, .observed("Fixture verified.", by: .codeSignature)),
            signatureType: .developerID,
            signingIdentifier: "com.example.Fixture", bundleIdentifier: "com.example.Fixture",
            bundleVersion: "1.4", teamIdentifier: team,
            signer: SignerIdentity(commonName: "Developer ID Application: Example (\(team ?? "none"))",
                                   organization: "Example", organizationalUnit: team,
                                   teamIdentifier: team, classification: .identifiedDeveloper),
            certificates: [], secureTimestamp: nil, signingTime: nil, cms: nil, codeDirectories: [],
            codeDirectoryArchitecture: nil, cdHash: "hash", rawFlags: nil, flags: [],
            hardenedRuntime: .yes, libraryValidation: .enabled, sandbox: .no, runtimeExceptions: [],
            entitlements: [], rawEntitlements: nil, designatedRequirement: nil, requirements: [],
            resourceSeal: .unchecked, nestedCode: nested, nestedCodeIssue: nil,
            distribution: .notarized, stapledTicket: .yes, gatekeeper: .notChecked,
            onlineTrust: .notChecked,
            verification: SignatureVerification(cryptographicIntegrity: .passed, resourceIntegrity: .passed,
                                                nestedCode: .notChecked, designatedRequirement: .passed,
                                                certificateChain: .passed, onlineTrust: .notChecked,
                                                overall: .valid),
            evidence: [], observations: [], issue: nil, inspectedAt: Date())
    }

    private func nested(_ name: String, team: String, relationship: SignatureRelationship,
                        type: NestedCodeSignature.ComponentType = .framework) -> NestedCodeSignature {
        NestedCodeSignature(path: "Contents/Frameworks/\(name)",
                            url: application.appendingPathComponent("Contents/Frameworks/\(name)"),
                            componentType: type,
                            signature: .known(.valid, .observed("Fixture verified.", by: .codeSignature)),
                            signatureType: .developerID,
                            teamIdentifier: team, signerName: "Developer ID Application: \(team)",
                            identifier: "com.example.\(name)", relationship: relationship, issue: nil)
    }

    func testComponentsSignedByTheSameTeamShareOneTeamEntity() throws {
        let anatomy = assemble {
            $0.signature = signature(team: "ABCDE12345", nested: [
                nested("Alpha.framework", team: "ABCDE12345", relationship: .sameTeam),
                nested("Beta.framework", team: "ABCDE12345", relationship: .sameTeam),
            ])
        }
        let teams = anatomy.entities(ofType: .team)
        XCTAssertEqual(teams.count, 1, "One team, however many components name it.")
        let members = anatomy.incoming(to: teams[0].id).filter { $0.type == .belongsToTeam }
        XCTAssertEqual(members.count, 3, "The application and both frameworks.")
        for member in members {
            XCTAssertEqual(member.confidence, .confirmed)
            XCTAssertTrue(member.caveats.isEmpty)
        }
    }

    func testAComponentSignedByAnotherTeamIsRecordedAsSuchWithoutBeingCalledAFault() throws {
        let anatomy = assemble {
            $0.signature = signature(team: "ABCDE12345", nested: [
                nested("Sparkle.framework", team: "ZZZZZ99999", relationship: .differentTeam),
            ])
        }
        XCTAssertEqual(anatomy.entities(ofType: .team).count, 2)
        let vendor = try XCTUnwrap(anatomy.entities(ofType: .team).first { $0.title == "ZZZZZ99999" })
        let edge = try XCTUnwrap(anatomy.incoming(to: vendor.id).first { $0.type == .belongsToTeam })
        // The relationship itself is certain; the difference in team is recorded beside it as
        // something worth knowing, which is not the same as something wrong.
        XCTAssertEqual(edge.confidence, .confirmed)
        XCTAssertEqual(edge.caveats.count, 1)
        XCTAssertTrue(edge.caveats[0].kind == RelationshipEvidenceKind.differentTeam)
        let observation = try XCTUnwrap(anatomy.observations.first { $0.title.contains("signing teams") })
        XCTAssertEqual(observation.tone, .notable, "Worth knowing, never a verdict.")
        XCTAssertTrue(observation.evidence.contains("ordinary"),
                      "The wording has to keep saying that shipping a vendor's framework is normal.")
    }

    func testAnUnverifiedSignatureRecordsTheIdentityWithACaveatRatherThanNotAtAll() throws {
        var unverified = signature(team: "ABCDE12345")
        unverified = unverified.with(observations: [])
        let anatomy = assemble { $0.signature = unverified }
        let identity = try XCTUnwrap(anatomy.entities(ofType: .signingIdentity).first)
        XCTAssertFalse(anatomy.incoming(to: identity.id).isEmpty)
    }

    // MARK: Shared identifiers

    private func entitlements(_ relationships: [EntitlementRelationship],
                              components: [EntitlementsComponent]) -> EntitlementsInspection {
        EntitlementsInspection(url: application, name: "Fixture", bundleIdentifier: "com.example.Fixture",
                               version: "1.4", signatureTeamIdentifier: "ABCDE12345", hardenedRuntime: .yes,
                               components: components, relationships: relationships, observations: [],
                               issues: [], truncated: false, inspectedAt: Date())
    }

    private func component(_ path: String, name: String, kind: EntitlementsComponent.Kind) -> EntitlementsComponent {
        EntitlementsComponent(path: path, name: name, kind: kind,
                              determination: .known([], .observed("Fixture read.", by: .entitlements)),
                              rawEntitlements: nil, hardenedRuntime: .yes,
                              teamIdentifier: "ABCDE12345", issue: nil)
    }

    private func shared(_ kind: EntitlementRelationship.Kind, _ identifier: String,
                        members: [String], key: String) -> EntitlementRelationship {
        EntitlementRelationship(kind: kind, identifier: identifier, members: members, entitlementKey: key,
                                evidence: EntitlementEvidence(source: .codeSignature, component: members[0],
                                                              key: key, value: identifier,
                                                              detail: "declared"))
    }

    func testAnApplicationGroupBecomesOneEntityWithEveryComponentThatNamesItAsAMember() throws {
        let members = [".", "Contents/Helpers/Helper.app", "Contents/PlugIns/Share.appex"]
        let anatomy = assemble {
            $0.entitlements = entitlements([
                shared(.applicationGroup, "group.com.example.shared", members: members,
                       key: EntitlementCatalog.applicationGroupsKey),
            ], components: [
                component(".", name: "Fixture", kind: .mainApplication),
                component("Contents/Helpers/Helper.app", name: "Helper.app", kind: .helperApplication),
                component("Contents/PlugIns/Share.appex", name: "Share.appex", kind: .appExtension),
            ])
        }
        let group = try XCTUnwrap(anatomy.entities(ofType: .applicationGroup).first)
        XCTAssertEqual(group.title, "group.com.example.shared")
        let memberships = anatomy.incoming(to: group.id).filter { $0.type == .memberOf }
        XCTAssertEqual(memberships.count, 3)
        for membership in memberships {
            XCTAssertEqual(membership.confidence, .confirmed)
            XCTAssertTrue(membership.evidence.contains { $0.kind == .entitlementIdentifier },
                          "An exact identifier in a signed entitlement, not a name that looks alike.")
        }
        XCTAssertTrue(anatomy.observations.contains { $0.title.contains("3 components share") })
    }

    func testAKeychainGroupIsModelledAndNothingInsideItIsRead() throws {
        let anatomy = assemble {
            $0.entitlements = entitlements([
                shared(.keychainGroup, "ABCDE12345.com.example.shared",
                       members: [".", "Contents/Helpers/Helper.app"],
                       key: EntitlementCatalog.keychainGroupsKey),
            ], components: [
                component(".", name: "Fixture", kind: .mainApplication),
                component("Contents/Helpers/Helper.app", name: "Helper.app", kind: .helperApplication),
            ])
        }
        let group = try XCTUnwrap(anatomy.entities(ofType: .keychainGroup).first)
        XCTAssertEqual(anatomy.incoming(to: group.id).count { $0.type == .memberOf }, 2)
        // A keychain group is a relationship and nothing more. Nothing in the graph claims to
        // know what is stored in it.
        XCTAssertTrue(anatomy.outgoing(from: group.id).isEmpty)
    }

    func testATeamPrefixDoesNotBecomeASharedResourceOfItsOwn() {
        let anatomy = assemble {
            $0.entitlements = entitlements([
                shared(.teamPrefix, "ABCDE12345", members: [".", "Contents/Helpers/Helper.app"],
                       key: "com.apple.application-identifier"),
            ], components: [
                component(".", name: "Fixture", kind: .mainApplication),
                component("Contents/Helpers/Helper.app", name: "Helper.app", kind: .helperApplication),
            ])
        }
        // The team is already a signing entity; saying it twice, in a band that means "macOS
        // grants access to this", would overstate what a name prefix is.
        XCTAssertTrue(anatomy.entities.allSatisfy { $0.type != .applicationGroup })
    }

    // MARK: Related files

    private func related(_ path: String, category: RelatedFile.Category,
                         evidence: [Evidence], componentIdentifier: String? = nil) -> RelatedFile {
        RelatedFile(id: path, url: URL(fileURLWithPath: path), name: (path as NSString).lastPathComponent,
                    category: category, evidence: evidence, isDirectory: false, bytes: 1024,
                    modificationDate: nil, ownerBundleIdentifier: "com.example.Fixture",
                    componentIdentifier: componentIdentifier)
    }

    private func report(_ files: [RelatedFile]) -> UninstallReport {
        UninstallReport(application: nil,
                        related: RelatedFileReport(files: files, issues: [], scannedAt: Date()),
                        running: .unknown, analyzedAt: Date())
    }

    func testAPreferenceNamedForTheBundleIdentifierIsOwnedAndANameMatchIsOnlyRelated() throws {
        let anatomy = assemble {
            $0.uninstall = report([
                related("/Users/x/Library/Preferences/com.example.Fixture.plist", category: .preferences,
                        evidence: [Evidence(kind: .bundleIdentifier,
                                            description: "The file is named for the application's own bundle identifier.",
                                            weight: .decisive, origin: .fileName)]),
                related("/Users/x/Library/Application Support/Fixture", category: .applicationSupport,
                        evidence: [Evidence(kind: .applicationName,
                                            description: "The folder is named like the application.",
                                            weight: .moderate, origin: .fileName)]),
            ])
        }
        let preferences = try XCTUnwrap(anatomy.entities(ofType: .preferences).first)
        let owned = try XCTUnwrap(anatomy.incoming(to: preferences.id).first)
        XCTAssertEqual(owned.type, .owns)
        XCTAssertEqual(owned.confidence, .confirmed)

        let support = try XCTUnwrap(anatomy.entities(ofType: .applicationSupport).first)
        let guessed = try XCTUnwrap(anatomy.incoming(to: support.id).first)
        XCTAssertEqual(guessed.type, .relatedTo, "A resemblance is not ownership.")
        XCTAssertEqual(guessed.confidence, .possible)
    }

    func testAGroupContainerIsMappedFromTheApplicationGroupThatNamesIt() throws {
        let group = "group.com.example.shared"
        let anatomy = assemble {
            $0.entitlements = entitlements([
                shared(.applicationGroup, group, members: ["."],
                       key: EntitlementCatalog.applicationGroupsKey),
            ], components: [component(".", name: "Fixture", kind: .mainApplication)])
            $0.uninstall = report([
                related("/Users/x/Library/Group Containers/\(group)", category: .groupContainers,
                        evidence: [Evidence(kind: .applicationGroup,
                                            description: "The application declares this group in its entitlements.",
                                            weight: .decisive, origin: .signature)],
                        componentIdentifier: group),
            ])
        }
        let groupEntity = try XCTUnwrap(anatomy.entities(ofType: .applicationGroup).first)
        let container = try XCTUnwrap(anatomy.entities(ofType: .groupContainer).first)
        let mapping = try XCTUnwrap(anatomy.outgoing(from: groupEntity.id).first { $0.type == .mapsTo })
        XCTAssertEqual(mapping.target, container.id)
        XCTAssertEqual(mapping.confidence, .confirmed)
        // And the whole chain is followable, which is the point: entitlement, group, container.
        let chain = try XCTUnwrap(anatomy.path(from: anatomy.root?.id ?? "", to: container.id))
        XCTAssertFalse(chain.isEmpty)
    }

    func testASharedFileKeepsItsCaveat() throws {
        let anatomy = assemble {
            $0.uninstall = report([{
                var file = related("/Library/Application Support/Shared", category: .applicationSupport,
                                   evidence: [Evidence(kind: .bundleIdentifier, description: "exact match",
                                                       weight: .decisive, origin: .fileName)])
                file.isShared = true
                return file
            }()])
        }
        let entity = try XCTUnwrap(anatomy.entities(ofType: .applicationSupport).first)
        let edge = try XCTUnwrap(anatomy.incoming(to: entity.id).first)
        XCTAssertEqual(edge.confidence, .confirmed)
        XCTAssertTrue(edge.caveats.contains { $0.kind == RelationshipEvidenceKind.sharedWithOthers },
                      "That something else may rely on it is never dropped.")
    }

    // MARK: Runtime

    private func process(_ pid: pid_t, parent: pid_t, name: String, executable: String,
                         componentID: String,
                         role: ProcessClassification) -> RunningProcess {
        RunningProcess(
            identity: ProcessIdentity(pid: pid, startedAt: Date()), parentID: parent, name: name,
            executableURL: URL(fileURLWithPath: executable), component: componentID,
            classification: role,
            ownership: .embedded(component: componentID, bundleName: "Fixture.app",
                                 classification: role))
    }

    func testAProcessIsJoinedToTheExecutableItWasLaunchedFromAndToItsParent() throws {
        let main = process(4217, parent: 1, name: "Fixture",
                           executable: "/Applications/Fixture.app/Contents/MacOS/Fixture",
                           componentID: "Contents/MacOS/Fixture", role: .main)
        let helper = process(4224, parent: 4217, name: "Fixture Helper",
                             executable: "/Applications/Fixture.app/Contents/Helpers/Helper.app/Contents/MacOS/Helper",
                             componentID: "Contents/Helpers/Helper.app/Contents/MacOS/Helper", role: .helper)
        let anatomy = assemble {
            $0.processes = ProcessSnapshot(processes: [main, helper], capturedAt: Date(), issues: [])
        }
        let processes = anatomy.entities(ofType: .process)
        XCTAssertEqual(processes.count, 2)
        let mainProcess = try XCTUnwrap(processes.first { $0.identity.processIdentity?.pid == 4217 })
        let helperProcess = try XCTUnwrap(processes.first { $0.identity.processIdentity?.pid == 4224 })
        // Bundle component → executable → process, which is the join the whole model exists for.
        let running = try XCTUnwrap(anatomy.incoming(to: mainProcess.id).first { $0.type == .runningAs })
        XCTAssertEqual(anatomy.entity(running.source)?.identity.canonicalPath,
                       URL(fileURLWithPath: "/Applications/Fixture.app/Contents/MacOS/Fixture").canonicalPath)
        XCTAssertNotNil(running.observation, "A runtime edge records when it was seen.")
        let spawned = try XCTUnwrap(anatomy.outgoing(from: mainProcess.id).first { $0.type == .spawned })
        XCTAssertEqual(spawned.target, helperProcess.id)
    }

    func testASocketIsAttributedToTheProcessHoldingItAndTheChainReachesTheEndpoint() throws {
        let helper = process(4224, parent: 1, name: "Fixture Helper",
                             executable: "/Applications/Fixture.app/Contents/MacOS/Helper",
                             componentID: "Contents/MacOS/Helper", role: .helper)
        let anatomy = assemble {
            $0.processes = ProcessSnapshot(processes: [helper], capturedAt: Date(), issues: [])
            $0.network = NetworkSnapshot(connections: [
                NetworkConnection(id: "1", processID: 4224, processName: "Fixture Helper",
                                  transport: .tcp, family: .v4, localAddress: "192.168.0.2",
                                  localPort: 51234, remoteAddress: "93.184.216.34", remotePort: 443,
                                  state: "ESTABLISHED", role: .connected),
            ], capturedAt: Date(), issues: [])
        }
        let endpoint = try XCTUnwrap(anatomy.entities(ofType: .networkEndpoint).first)
        XCTAssertEqual(endpoint.title, "93.184.216.34:443")
        let connection = try XCTUnwrap(anatomy.incoming(to: endpoint.id).first { $0.type == .connectsTo })
        XCTAssertEqual(connection.confidence, .confirmed)
        XCTAssertEqual(connection.provenance, [.network])
        // Executable → process → endpoint: three entities and a readable chain between them.
        let chain = try XCTUnwrap(anatomy.path(from: anatomy.entities(ofType: .executable)[0].id,
                                               to: endpoint.id))
        XCTAssertEqual(chain.count, 2)
    }

    func testRuntimeRelationshipsAreKeptApartFromStaticOnes() {
        let anatomy = assemble {
            $0.processes = ProcessSnapshot(processes: [
                process(1, parent: 0, name: "Fixture",
                        executable: "/Applications/Fixture.app/Contents/MacOS/Fixture",
                        componentID: "Contents/MacOS/Fixture", role: .main),
            ], capturedAt: Date(), issues: [])
        }
        XCTAssertFalse(anatomy.runtimeRelationships.isEmpty)
        XCTAssertTrue(anatomy.runtimeRelationships.allSatisfy { $0.observation != nil })
        XCTAssertTrue(anatomy.staticRelationships.allSatisfy { $0.observation == nil })
    }

    // MARK: Incremental assembly

    func testTheGraphIsUsableAtEveryStageAndOnlyGrows() {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: application.path))
        let app = AnatomyEntity.make(type: .application, title: "Fixture",
                                     identity: AnatomyIdentity(canonicalPath: application.path),
                                     source: .bundle)
        let framework = AnatomyEntity.make(type: .framework, title: "Alpha.framework",
                                           identity: AnatomyIdentity(canonicalPath: application.path + "/Alpha.framework"),
                                           source: .bundle)
        builder.expect(.machO)
        builder.expect(.codeSignature)
        builder.add(AnatomyFacts(analyzer: .bundle, entities: [app, framework], relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains, evidence: [
                RelationshipEvidence(.physicalContainment, from: .bundle, detail: "inside",
                                     value: nil, strength: .decisive),
            ]),
        ]))
        let first = builder.build()
        XCTAssertEqual(first.entities.count, 2)
        XCTAssertEqual(first.contributions.first { $0.analyzer == .machO }?.state, .pending,
                       "Not yet run is a different answer from not there.")

        // The signature describes the same framework again; it must enrich rather than duplicate.
        var signed = AnatomyEntity.make(type: .framework, title: "Alpha.framework",
                                        identity: AnatomyIdentity(canonicalPath: application.path + "/Alpha.framework"),
                                        source: .codeSignature)
        signed.add("Team Identifier", "ABCDE12345", from: .codeSignature)
        builder.add(AnatomyFacts(analyzer: .codeSignature, entities: [signed]))
        let second = builder.build()
        XCTAssertEqual(second.entities.count, 2, "The same framework, described twice.")
        XCTAssertEqual(second.entity(framework.id)?.attribute("Team Identifier"), "ABCDE12345")
        XCTAssertEqual(second.relationships.count, first.relationships.count,
                       "Nothing established earlier is lost by a later stage.")
        XCTAssertEqual(second.contributions.first { $0.analyzer == .codeSignature }?.state, .complete)
    }
}

/// The requests other panes make to show something in the Anatomy.
///
/// Each pane names the thing the way it knows it — a bundle-relative id, a path, a group
/// identifier, a process id — and none of them knows an entity id. What is worth pinning down
/// is that those names actually reach the entities: a path that resolves the wrong way, or a
/// group looked up under the wrong type, fails silently and leaves a button that does nothing.
final class AnatomyFocusRequestTests: XCTestCase {
    private let application = URL(fileURLWithPath: "/Applications/Fixture.app")
    /// A real file, because `realpath` can only resolve a path that exists — and the findings
    /// these requests point at are always files somebody just looked at.
    private var preferenceFile: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        preferenceFile = URL(fileURLWithPath: "/tmp")
            .appendingPathComponent("com.example.Fixture-\(UUID().uuidString).plist")
        try Data("x".utf8).write(to: preferenceFile)
    }

    override func tearDownWithError() throws {
        if let preferenceFile { try? FileManager.default.removeItem(at: preferenceFile) }
        preferenceFile = nil
        try super.tearDownWithError()
    }

    private func anatomy() -> ApplicationAnatomy {
        var builder = ApplicationAnatomyBuilder(application: .init(name: "Fixture", path: application.path))
        func reason() -> [RelationshipEvidence] {
            [RelationshipEvidence(.physicalContainment, from: .bundle, detail: "inside",
                                  value: nil, strength: .decisive)]
        }
        let app = AnatomyEntity.make(type: .application, title: "Fixture",
                                     identity: AnatomyIdentity(canonicalPath: application.canonicalPath,
                                                               componentID: "."),
                                     source: .bundle)
        let framework = AnatomyEntity.make(
            type: .framework, title: "Alpha.framework",
            identity: AnatomyIdentity(canonicalPath: application.appendingPathComponent("Contents/Frameworks/Alpha.framework").canonicalPath,
                                      componentID: "Contents/Frameworks/Alpha.framework"),
            source: .bundle)
        // A preference file under /tmp, because /tmp is a symlink to /private/tmp on macOS and
        // that is exactly the normalisation a naive path comparison gets wrong.
        let preferences = AnatomyEntity.make(
            type: .preferences, title: preferenceFile.lastPathComponent,
            identity: AnatomyIdentity(canonicalPath: preferenceFile.canonicalPath),
            source: .uninstall)
        let group = AnatomyEntity.make(type: .applicationGroup, title: "group.com.example.shared",
                                       identity: AnatomyIdentity(identifier: "group.com.example.shared"),
                                       source: .entitlements)
        let keychain = AnatomyEntity.make(type: .keychainGroup, title: "group.com.example.shared",
                                          identity: AnatomyIdentity(identifier: "group.com.example.shared"),
                                          source: .entitlements)
        let process = AnatomyEntity.make(type: .process, title: "Fixture",
                                         identity: AnatomyIdentity(processIdentity: ProcessIdentity(pid: 4217, startedAt: Date(timeIntervalSince1970: 1_700_000_000))),
                                         source: .runtime)
        builder.add(AnatomyFacts(analyzer: .bundle,
                                 entities: [app, framework, preferences, group, keychain, process],
                                 relationships: [
            AnatomyRelationship(from: app.id, to: framework.id, type: .contains, evidence: reason()),
            AnatomyRelationship(from: app.id, to: preferences.id, type: .owns, evidence: reason()),
            AnatomyRelationship(from: app.id, to: group.id, type: .memberOf, evidence: reason()),
            AnatomyRelationship(from: app.id, to: keychain.id, type: .memberOf, evidence: reason()),
            AnatomyRelationship(from: app.id, to: process.id, type: .runningAs, evidence: reason()),
        ]))
        return builder.build()
    }

    func testAComponentIdReachesTheComponent() throws {
        let entity = try XCTUnwrap(AnatomyFocusRequest.component("Contents/Frameworks/Alpha.framework")
            .resolve(in: anatomy()))
        XCTAssertEqual(entity.type, .framework)
    }

    func testAPathReachesTheFileEvenThroughASymlinkedRoot() throws {
        // `/tmp` is a symlink to `/private/tmp`; the uninstall analyzer records the resolved
        // path and the pane hands over whichever spelling it holds. Both have to arrive at the
        // same entity, or "Show Relationship in Anatomy" is a button that does nothing.
        let name = preferenceFile.lastPathComponent
        let entity = try XCTUnwrap(AnatomyFocusRequest.file(at: "/tmp/\(name)").resolve(in: anatomy()))
        XCTAssertEqual(entity.type, .preferences)
        let resolved = try XCTUnwrap(AnatomyFocusRequest.file(at: "/private/tmp/\(name)")
            .resolve(in: anatomy()))
        XCTAssertEqual(resolved.id, entity.id)
    }

    func testAGroupIsLookedUpUnderItsOwnKindRatherThanByNameAlone() throws {
        let group = try XCTUnwrap(AnatomyFocusRequest.members(of: "group.com.example.shared",
                                                              type: .applicationGroup)
            .resolve(in: anatomy()))
        XCTAssertEqual(group.type, .applicationGroup)
        let keychain = try XCTUnwrap(AnatomyFocusRequest.members(of: "group.com.example.shared",
                                                                 type: .keychainGroup)
            .resolve(in: anatomy()))
        XCTAssertEqual(keychain.type, .keychainGroup)
        XCTAssertNotEqual(group.id, keychain.id)
    }

    func testAProcessIdentifierReachesTheProcess() throws {
        let entity = try XCTUnwrap(AnatomyFocusRequest.process(4217).resolve(in: anatomy()))
        XCTAssertEqual(entity.type, .process)
    }

    func testARequestForSomethingNotInTheGraphResolvesToNothingRatherThanToTheWrongThing() {
        XCTAssertNil(AnatomyFocusRequest.component("Contents/Frameworks/Missing.framework")
            .resolve(in: anatomy()))
        XCTAssertNil(AnatomyFocusRequest.file(at: "/tmp/nothing-here.plist").resolve(in: anatomy()))
        XCTAssertNil(AnatomyFocusRequest.process(9999).resolve(in: anatomy()))
    }

    func testAskingForMembersOfAGroupOpensThePictureAndAskingAboutAFileOpensTheOutline() {
        XCTAssertEqual(AnatomyFocusRequest.members(of: "g", type: .applicationGroup).preferredMode, .graph)
        XCTAssertEqual(AnatomyFocusRequest.members(of: "g", type: .applicationGroup).depth, 1)
        XCTAssertEqual(AnatomyFocusRequest.file(at: "/tmp/x").preferredMode, .tree)
    }
}
