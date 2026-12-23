import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorHistoryTests: XCTestCase {
    let a = UpdateMonitorEvidence.Scope(digest: String(repeating:"a",count:64))
    let b = UpdateMonitorEvidence.Scope(digest: String(repeating:"b",count:64))
    let now = Date(timeIntervalSince1970:1_800_000_000)

    func evidence(scope:UpdateMonitorEvidence.Scope?=nil, offset:Double=0, version:String="2.4",
                  components:UpdateMonitorEvidence.Section<UpdateMonitorEvidence.Component> = .complete([.init(path:"Contents/MacOS/Main",kind:"Main Executable")]),
                  declarations:UpdateMonitorEvidence.Section<UpdateMonitorEvidence.PrivacyFact> = .complete([.init(component:".",category:"Microphone",key:"NSMicrophoneUsageDescription")]),
                  jobs:UpdateMonitorEvidence.Section<UpdateMonitorEvidence.Job> = .complete([.init(path:"Contents/Library/LaunchAgents/example.plist",label:"com.example.job",kind:"Launch Agent",bundledProgram:"Contents/MacOS/Main")]),
                  signing:SignatureStatus = .valid) -> UpdateMonitorEvidence {
        .init(scope:scope ?? a,inspectedAt:now.addingTimeInterval(offset),version:version,build:"24",
            components:components,declarations:declarations,signingCapabilities:.unavailable,
            launchd:jobs,localSignature:signing)
    }

    func testFailureRetainsBaselineAndDistinctStatusAndScope() throws {
        var history=UpdateMonitorHistory()
        let first=evidence()
        XCTAssertEqual(history.record(.accepted(first),approvedScope:a,attemptedAt:now,explicitlyApproved:false),.notApproved)
        XCTAssertEqual(history.record(.accepted(first),approvedScope:b,attemptedAt:now,explicitlyApproved:true),.invalid)
        XCTAssertEqual(history.record(.accepted(first),approvedScope:a,attemptedAt:now,explicitlyApproved:true),.recorded)
        for (index,outcome,status) in [(1,UpdateMonitorCapture.Outcome.invalidSignature,UpdateMonitorHistory.AttemptStatus.invalidSignature),
                                      (2,.unavailable,.unavailable),(3,.signingIdentityChanged,.signingIdentityChanged),(4,.changed,.changed)] {
            XCTAssertEqual(history.record(outcome,approvedScope:a,attemptedAt:now.addingTimeInterval(Double(index)),explicitlyApproved:true),.failedAttemptRecorded)
            XCTAssertEqual(history.latestAttempt(for:a)?.status,status)
            XCTAssertEqual(history.snapshots(for:a),[first])
        }
        let bytes=try history.encoded()
        XCTAssertEqual(history.record(.notApproved,approvedScope:a,attemptedAt:now.addingTimeInterval(5),explicitlyApproved:true),.notApproved)
        XCTAssertEqual(try history.encoded(),bytes)
        XCTAssertEqual(history.record(.accepted(evidence(offset:2)),approvedScope:a,attemptedAt:now.addingTimeInterval(6),explicitlyApproved:true),.stale)
        let same=evidence(offset:7)
        XCTAssertEqual(history.record(.accepted(same),approvedScope:a,attemptedAt:same.inspectedAt,explicitlyApproved:true),.unchanged)
        XCTAssertEqual(history.snapshots(for:a),[first])
        XCTAssertEqual(history.latestAttempt(for:a)?.attemptedAt,same.inspectedAt)
        XCTAssertEqual(history.record(.accepted(evidence(scope:b)),approvedScope:b,attemptedAt:now,explicitlyApproved:true),.recorded)
        let later=evidence(offset:8,version:"2.5",components:.partial)
        XCTAssertEqual(history.record(.accepted(later),approvedScope:a,attemptedAt:later.inspectedAt,explicitlyApproved:true),.recorded)
        let beforeAfter=history.snapshots(for:a)
        let diff=try XCTUnwrap(UpdateMonitorEvidence.compare(beforeAfter[0],beforeAfter[1]))
        XCTAssertTrue(diff.versionChanged)
        XCTAssertEqual(diff.components,.notComparable)
        let restored=try UpdateMonitorHistory.decoded(history.encoded())
        XCTAssertEqual(restored,history)
        history.forget(a,explicitlyApproved:false)
        XCTAssertEqual(history,restored)
        history.forget(a,explicitlyApproved:true)
        XCTAssertNil(history.latestAttempt(for:a))
        XCTAssertEqual(history.snapshots(for:b).count,1)
    }

    func testBoundedRetentionAndCapacityNeverEvictOtherScopes() throws {
        var history=UpdateMonitorHistory()
        for i in 0..<18 {
            let item=evidence(offset:Double(i),version:String(i))
            XCTAssertEqual(history.record(.accepted(item),approvedScope:a,attemptedAt:item.inspectedAt,explicitlyApproved:true),.recorded)
        }
        XCTAssertEqual(history.snapshots(for:a).count,12)
        XCTAssertEqual(history.snapshots(for:a).first?.version,"6")
        for i in 0..<63 {
            let key=UpdateMonitorEvidence.Scope(digest:String(format:"%064llx",UInt64(i)))
            XCTAssertEqual(history.record(.unavailable,approvedScope:key,attemptedAt:now,explicitlyApproved:true),.failedAttemptRecorded)
        }
        let original=try history.encoded()
        XCTAssertEqual(history.record(.unavailable,approvedScope:b,attemptedAt:now,explicitlyApproved:true),.capacity)
        XCTAssertEqual(try history.encoded(),original)
        XCTAssertEqual(try UpdateMonitorHistory.decoded(original),history)
    }

    func testSnapshotByteBudgetBoundaryPreservesHistory() throws {
        // Count all three existing evidence sections, not their JSON
        // representation; exercise the exact 512 KiB boundary.
        let baseline = evidence()
        guard case .complete(let declarations) = baseline.declarations,
              case .complete(let jobs) = baseline.launchd else { return XCTFail("Fixture unavailable") }
        var nonComponentBytes = 0
        for row in declarations {
            nonComponentBytes += row.component.utf8.count + row.category.utf8.count + row.key.utf8.count
        }
        for row in jobs {
            nonComponentBytes += row.path.utf8.count + row.kind.utf8.count + row.label.utf8.count
            nonComponentBytes += row.bundledProgram?.utf8.count ?? 0
        }
        let count = 600
        let kind = "Main Executable"
        func inventory(extra: Int) -> Set<UpdateMonitorEvidence.Component> {
            let bytes = 512 * 1024 - nonComponentBytes - count * kind.utf8.count + extra
            return Set((0..<count).map { index in
                let prefix = "Contents/Resources/fixture-\(index)/"
                let length = bytes / count + (index < bytes % count ? 1 : 0)
                let path = prefix + String(repeating: "a", count: length - prefix.utf8.count)
                return .init(path: path, kind: kind)
            })
        }
        var history = UpdateMonitorHistory()
        let exact = evidence(components: .complete(inventory(extra: 0)))
        XCTAssertEqual(history.record(.accepted(exact),approvedScope:a,attemptedAt:now,explicitlyApproved:true),.recorded)
        let saved = try history.encoded()
        XCTAssertEqual(try UpdateMonitorHistory.decoded(saved),history)
        let over = evidence(offset:1,version:"2.5",components:.complete(inventory(extra:1)))
        XCTAssertEqual(history.record(.accepted(over),approvedScope:a,attemptedAt:over.inspectedAt,explicitlyApproved:true),.capacity)
        XCTAssertEqual(try history.encoded(),saved)
    }

    func testRedactedStrictCanonicalCodecRejectsWrongMetadata() throws {
        var history=UpdateMonitorHistory()
        let first=evidence()
        XCTAssertEqual(history.record(.accepted(first),approvedScope:a,attemptedAt:now,explicitlyApproved:true),.recorded)
        let original=try history.encoded()
        let text=try XCTUnwrap(String(data:original,encoding:.utf8))
        for forbidden in ["rawEntitlements","actualPermissions","networkEndpoints","teamID","sourceURL","/Applications/","usageDescription"] {
            XCTAssertFalse(text.contains(forbidden))
        }
        XCTAssertEqual(try UpdateMonitorHistory.decoded(original).snapshots(for:a),[first])
        func mutate(_ change:(inout [String:Any])->Void) throws {
            var json=try XCTUnwrap(JSONSerialization.jsonObject(with:original) as? [String:Any])
            change(&json)
            let bytes=try JSONSerialization.data(withJSONObject:json,options:[.sortedKeys,.withoutEscapingSlashes])
            XCTAssertThrowsError(try UpdateMonitorHistory.decoded(bytes))
        }
        try mutate { $0["version"]=2 }
        try mutate { $0["rawPrivatePath"]="/Users/example/Private.app" }
        try mutate { root in
            var scopes=root["scopes"] as! [[String:Any]]; scopes.append(scopes[0]); root["scopes"]=scopes
        }
        try mutate { root in
            var scopes=root["scopes"] as! [[String:Any]]; scopes[0]["scope"]="/Applications/Other.app"; root["scopes"]=scopes
        }
        func snapshotMutation(_ change:(inout [String:Any])->Void) throws {
            try mutate { root in
                var scopes=root["scopes"] as! [[String:Any]]
                var rows=scopes[0]["snapshots"] as! [[String:Any]]
                change(&rows[0]); scopes[0]["snapshots"]=rows; root["scopes"]=scopes
            }
        }
        try snapshotMutation { snapshot in
            var components=snapshot["components"] as! [String:Any]
            components["rows"]=[["path":"/Users/example/private","kind":"Executable"]]; snapshot["components"]=components
        }
        try snapshotMutation { snapshot in
            var components=snapshot["components"] as! [String:Any]
            components["state"]="partial"; snapshot["components"]=components
        }
        try snapshotMutation { snapshot in
            var declarations=snapshot["declarations"] as! [String:Any]
            declarations["rows"]=[["component":".","category":"Camera","key":"NSMicrophoneUsageDescription"]]
            snapshot["declarations"]=declarations
        }
        try snapshotMutation { $0["actualPermissions"]=["Microphone":"granted"] }
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(text.replacingOccurrences(of:"\"version\":1",with:"\"version\":1,\"version\":1").utf8)))
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(repeating:32,count:UpdateMonitorHistory.maximumEncodedBytes+1)))
        XCTAssertEqual(history.record(.accepted(evidence(offset:1,components:.complete([.init(path:"../private",kind:"Executable")]))),approvedScope:a,attemptedAt:now.addingTimeInterval(1),explicitlyApproved:true),.invalid)
        XCTAssertEqual(try history.encoded(),original)
    }
    func testRealSignedReleaseCaptureRoundTripsWithoutRawIdentity() async throws {
        guard let path=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"],
              path.hasPrefix("/"), path.hasSuffix(".app") else {
            throw XCTSkip("Set APP_ANATOMY_UPDATE_MONITOR_FIXTURE to the already verified public artifact.")
        }
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard case .valid(let signed)=UpdateMonitorCapture.verifyOffline(url),
              signed.identifier=="com.laszlo-farkas.appanatomy", signed.team=="CNC5873L5X", signed.version=="0.1.3" else {
            return XCTFail("Public signed verifier failed")
        }
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(url,report:url,analysis:url,
            downloaded:false,inspectionDate:Date()))
        let approved=try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,
            reviewedVersion:signed.version,reviewedBuild:signed.build,
            reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true))
        let outcome=await UpdateMonitorCapture.capture(approved,stillApproved:{true})
        guard case .accepted(let evidence)=outcome else { return XCTFail("Actual capture refused") }
        var history=UpdateMonitorHistory()
        XCTAssertEqual(history.record(outcome,approvedScope:approved.scope,attemptedAt:Date(),explicitlyApproved:true),.recorded)
        let bytes=try history.encoded()
        let text=try XCTUnwrap(String(data:bytes,encoding:.utf8))
        XCTAssertFalse(text.contains(url.path))
        XCTAssertFalse(text.contains(signed.identifier))
        XCTAssertFalse(text.contains(signed.team))
        let recovered=try UpdateMonitorHistory.decoded(bytes)
        XCTAssertEqual(recovered.snapshots(for:approved.scope),[evidence])
        print("Real signed 0.1.3 evidence: exact typed round trip, no clear app path/identity/team.")
    }


    func testRootFingerprintDetectsSameVersionAndPreservesLegacyCodec() throws {
        var history=UpdateMonitorHistory()
        let legacy=evidence()
        XCTAssertEqual(history.record(.accepted(legacy),approvedScope:a,attemptedAt:legacy.inspectedAt,explicitlyApproved:true),.recorded)
        let v1=try history.encoded()
        XCTAssertTrue(String(decoding:v1,as:UTF8.self).contains("\"version\":1"))
        history=try UpdateMonitorHistory.decoded(v1)
        XCTAssertEqual(history.snapshots(for:a),[legacy])
        var first=evidence(offset:1);first.rootCodeFingerprint=String(repeating:"a",count:64)
        XCTAssertEqual(history.record(.accepted(first),approvedScope:a,attemptedAt:first.inspectedAt,explicitlyApproved:true),.recorded)
        XCTAssertEqual(UpdateMonitorEvidence.compare(legacy,first)?.rootCodeFingerprint,.notComparable)
        var again=evidence(offset:2);again.rootCodeFingerprint=first.rootCodeFingerprint
        XCTAssertEqual(history.record(.accepted(again),approvedScope:a,attemptedAt:again.inspectedAt,explicitlyApproved:true),.unchanged)
        var changed=evidence(offset:3);changed.rootCodeFingerprint=String(repeating:"b",count:64)
        XCTAssertEqual(history.record(.accepted(changed),approvedScope:a,attemptedAt:changed.inspectedAt,explicitlyApproved:true),.recorded)
        let diff=try XCTUnwrap(UpdateMonitorEvidence.compare(first,changed))
        XCTAssertEqual(diff.rootCodeFingerprint,.changed);XCTAssertFalse(diff.versionChanged);XCTAssertFalse(diff.buildChanged)
        XCTAssertEqual(diff.components,.compared(added:[],removed:[]))
        let v2=try history.encoded(),text=String(decoding:v2,as:UTF8.self)
        XCTAssertTrue(text.contains("\"version\":2"))
        XCTAssertEqual(try UpdateMonitorHistory.decoded(v2).snapshots(for:a),[legacy,first,changed])
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(text.replacingOccurrences(of:"\"version\":2",with:"\"version\":1").utf8)))
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(text.replacingOccurrences(of:String(repeating:"b",count:64),with:"invalid").utf8)))
        var invalid=evidence(offset:4);invalid.rootCodeFingerprint="/private/path"
        XCTAssertEqual(history.record(.accepted(invalid),approvedScope:a,attemptedAt:invalid.inspectedAt,explicitlyApproved:true),.invalid)
        XCTAssertEqual(try history.encoded(),v2)
    }

    func testSignatureFingerprintFramingAndBounds() {
        func signed(_ unique:Data,_ hashes:[Data])->UpdateMonitorCapture.SignedVersion {
            .init(identifier:"com.example.Fixture",team:"ABCDE12345",version:"2.4",build:"24",
                  codeDirectory:unique,codeHashes:hashes)
        }
        let one=signed(Data([1,2]),[Data([3]),Data([4])])
        let reordered=signed(Data([1,2]),[Data([4]),Data([3]),Data([3])])
        XCTAssertEqual(one.fingerprint,reordered.fingerprint)
        XCTAssertTrue(UpdateMonitorEvidence.validFingerprint(one.fingerprint ?? ""))
        XCTAssertNotEqual(one.fingerprint,signed(Data([1]),[Data([2,3]),Data([4])]).fingerprint)
        XCTAssertNotEqual(one.fingerprint,signed(Data([1,2]),[Data([3]),Data([5])]).fingerprint)
        XCTAssertNil(signed(Data(),[Data([1])]).fingerprint)
        XCTAssertNil(signed(Data([1]),Array(repeating:Data([2]),count:17)).fingerprint)
        XCTAssertNil(signed(Data([1]),[Data(repeating:2,count:65)]).fingerprint)
    }

    func testRootCapabilityKeysAreNarrowAndFailClosed() throws {
        typealias Capture=UpdateMonitorCapture
        let microphone="com.apple.security.device.audio-input"
        let target="com.apple.security.temporary-exception.apple-events"
        let mic=UpdateMonitorEvidence.PrivacyFact(component:".",category:"Microphone",key:microphone)
        let automation=UpdateMonitorEvidence.PrivacyFact(component:".",category:"Automation",key:target)
        XCTAssertEqual(Capture.rootCapabilityKeys(nil),.unavailable)
        XCTAssertEqual(Capture.rootCapabilityKeys(["unknown.private.name":"secret"]),.complete([]))
        XCTAssertEqual(Capture.rootCapabilityKeys([microphone:false]),.complete([]))
        XCTAssertEqual(Capture.rootCapabilityKeys([microphone:1]),.partial)
        XCTAssertEqual(Capture.rootCapabilityKeys([microphone:true,target:["com.example.private-app"]]),.complete([mic,automation]))
        XCTAssertEqual(Capture.rootCapabilityKeys([target:[] as [String]]),.complete([]))
        XCTAssertEqual(Capture.rootCapabilityKeys([target:[""]]),.partial)
        XCTAssertEqual(Capture.rootCapabilityKeys(Dictionary(uniqueKeysWithValues:(0..<257).map { ("unknown.\($0)",true) })),.partial)
    }

    func testRootCapabilityHistoryPreservesComparisonGapsAndSchema() throws {
        let mic=UpdateMonitorEvidence.PrivacyFact(component:".",category:"Microphone",key:"com.apple.security.device.audio-input")
        let legacy=evidence()
        var history=UpdateMonitorHistory()
        XCTAssertEqual(history.record(.accepted(legacy),approvedScope:a,attemptedAt:legacy.inspectedAt,explicitlyApproved:true),.recorded)
        let v1=try history.encoded()
        XCTAssertTrue(String(decoding:v1,as:UTF8.self).contains("\"version\":1"))
        var before=evidence(offset:1);before.rootCapabilities = .complete([])
        var after=evidence(offset:2);after.rootCapabilities = .complete([mic])
        var partial=evidence(offset:3);partial.rootCapabilities = .partial
        for item in [before,after,partial] {
            XCTAssertEqual(history.record(.accepted(item),approvedScope:a,attemptedAt:item.inspectedAt,explicitlyApproved:true),.recorded)
        }
        XCTAssertEqual(UpdateMonitorEvidence.compare(legacy,before)?.rootCapabilities,.notComparable)
        XCTAssertEqual(UpdateMonitorEvidence.compare(before,after)?.rootCapabilities,.compared(added:[mic],removed:[]))
        XCTAssertEqual(UpdateMonitorEvidence.compare(after,partial)?.rootCapabilities,.notComparable)
        XCTAssertEqual(UpdateMonitorEvidence.compare(before,after)?.signingCapabilities,.notComparable)
        XCTAssertEqual(after.actualPermissions,.unavailable)
        let bytes=try history.encoded(),text=String(decoding:bytes,as:UTF8.self)
        XCTAssertTrue(text.contains("\"version\":3"))
        XCTAssertEqual(try UpdateMonitorHistory.decoded(bytes).snapshots(for:a),[legacy,before,after,partial])
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(text.replacingOccurrences(of:"\"version\":3",with:"\"version\":2").utf8)))
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(Data(text.replacingOccurrences(of:mic.key,with:"unknown.private.path").utf8)))
        var invalid=evidence(offset:4)
        invalid.rootCapabilities = .complete([.init(component:"Contents/Other.app",category:mic.category,key:mic.key)])
        XCTAssertEqual(history.record(.accepted(invalid),approvedScope:a,attemptedAt:invalid.inspectedAt,explicitlyApproved:true),.invalid)
        XCTAssertEqual(try history.encoded(),bytes)
    }

}
