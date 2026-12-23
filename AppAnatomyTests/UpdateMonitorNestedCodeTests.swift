import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class UpdateMonitorNestedCodeTests:XCTestCase {
    let path="Contents/Helpers/Tool",extensionPath="Contents/PlugIns/Example.appex"
    let hashA=String(repeating:"a",count:64),hashB=String(repeating:"b",count:64)
    let scope=UpdateMonitorEvidence.Scope(digest:String(repeating:"c",count:64))
    func evidence(offset:Double,section:UpdateMonitorEvidence.Section<UpdateMonitorEvidence.NestedCode>)->UpdateMonitorEvidence {
        let components:Set<UpdateMonitorEvidence.Component>
        if case .complete(let rows)=section {components=Set(rows.map{.init(path:$0.path,kind:$0.kind)})}
        else {components=[.init(path:path,kind:"Executable")]}
        return .init(scope:scope,inspectedAt:Date(timeIntervalSince1970:1_800_000_000+offset),
                     version:"1",build:"1",components:.complete(components),declarations:.unavailable,
                     signingCapabilities:.unavailable,launchd:.unavailable,localSignature:.valid,nestedCode:section)
    }

    func testExactPathChangesAndHistoricalCodecMigration() throws {
        let a=UpdateMonitorEvidence.NestedCode(path:path,kind:"Executable",fingerprint:hashA)
        let b=UpdateMonitorEvidence.NestedCode(path:path,kind:"Executable",fingerprint:hashB)
        let added=UpdateMonitorEvidence.NestedCode(path:extensionPath,kind:"App Extension",fingerprint:hashA)
        let before=evidence(offset:1,section:.complete([a]))
        let after=evidence(offset:2,section:.complete([b,added]))
        XCTAssertEqual(UpdateMonitorEvidence.compare(before,after)?.nestedCode,
                       .compared(added:[extensionPath],removed:[],changed:[path]))
        XCTAssertEqual(UpdateMonitorEvidence.compare(before,evidence(offset:3,section:.partial))?.nestedCode,.notComparable)
        let legacy=evidence(offset:0,section:.unavailable)
        XCTAssertEqual(UpdateMonitorEvidence.compare(legacy,before)?.nestedCode,.notComparable)
        var history=UpdateMonitorHistory()
        for item in [legacy,before,after] {
            XCTAssertEqual(history.record(.accepted(item),approvedScope:scope,attemptedAt:item.inspectedAt,explicitlyApproved:true),.recorded)
        }
        let bytes=try history.encoded()
        XCTAssertEqual(try UpdateMonitorHistory.decoded(bytes).snapshots(for:scope),[legacy,before,after])
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        XCTAssertEqual(object["version"] as? Int,4)
        var bad=object;bad["version"]=3
        XCTAssertThrowsError(try UpdateMonitorHistory.decoded(JSONSerialization.data(withJSONObject:bad,options:[.sortedKeys,.withoutEscapingSlashes])))
        let invalid=evidence(offset:4,section:.complete([.init(path:"/outside",kind:"Executable",fingerprint:hashA)]))
        XCTAssertEqual(history.record(.accepted(invalid),approvedScope:scope,attemptedAt:invalid.inspectedAt,explicitlyApproved:true),.invalid)
        let duplicate=evidence(offset:4,section:.complete([a,b]))
        XCTAssertEqual(history.record(.accepted(duplicate),approvedScope:scope,attemptedAt:duplicate.inspectedAt,explicitlyApproved:true),.invalid)
    }

    func testFingerprintFramingAndUnsafeTargets() throws {
        let one=Data([1]),two=Data([2,3])
        XCTAssertEqual(UpdateMonitorNestedCode.digest(unique:one,hashes:[one,two]),UpdateMonitorNestedCode.digest(unique:one,hashes:[two,one,one]))
        XCTAssertNotEqual(UpdateMonitorNestedCode.digest(unique:one,hashes:[two]),UpdateMonitorNestedCode.digest(unique:Data([1,2]),hashes:[Data([3])]))
        XCTAssertNil(UpdateMonitorNestedCode.digest(unique:Data(),hashes:[one]))
        let fixture=try BundleFixture(name:"UnsignedFixture.app")
        defer{fixture.remove()}
        let root=fixture.root.resolvingSymlinksInPath()
        try fixture.file(path,contents:Data([1,2,3]),executable:true)
        XCTAssertNil(UpdateMonitorNestedCode.verify(relative:path,root:root,directory:false))
        XCTAssertNil(UpdateMonitorNestedCode.verify(relative:"../Tool",root:root,directory:false))
        let alias=root.appendingPathComponent("Contents/Helpers/Alias")
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:root.appendingPathComponent(path))
        XCTAssertNil(UpdateMonitorNestedCode.verify(relative:"Contents/Helpers/Alias",root:root,directory:false))
    }

    func testOptionalRealPreviouslyNotarizedReleaseNestedCode() async throws {
        guard let raw=ProcessInfo.processInfo.environment["APP_ANATOMY_UPDATE_MONITOR_FIXTURE"] else {throw XCTSkip("No public signed artifact")}
        let root=URL(fileURLWithPath:raw).resolvingSymlinksInPath()
        guard case .valid(let signed)=UpdateMonitorCapture.verifyOffline(root) else {return XCTFail("root signature")}
        let subject=try XCTUnwrap(BundleDownloadProvenance.Subject.installed(root,report:root,analysis:root,downloaded:false,inspectionDate:Date()))
        let approval=try XCTUnwrap(UpdateMonitorCapture.approve(subject:subject,reviewedVersion:signed.version,reviewedBuild:signed.build,reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true))
        let outcome=await UpdateMonitorCapture.capture(approval,stillApproved:{true})
        guard case .accepted(let evidence)=outcome else{return XCTFail("capture unavailable: \(outcome)")}
        guard case .complete(let nested)=evidence.nestedCode else{return XCTFail("real nested local checks unavailable")}
        XCTAssertTrue(nested.contains(where:{$0.path=="Contents/Helpers/AppAnatomyUpdater"}))
        XCTAssertTrue(nested.contains(where:{$0.path=="Contents/PlugIns/AppAnatomyPreview.appex"}))
        for row in nested {
            XCTAssertTrue(UpdateMonitorEvidence.validNested(row))
            let type=try XCTUnwrap(BundleComponentType(rawValue:row.kind))
            XCTAssertEqual(UpdateMonitorNestedCode.verify(relative:row.path,root:root,directory:type.isBundle),row.fingerprint)
        }
        XCTAssertEqual(UpdateMonitorCapture.verifyOffline(root),.valid(signed))
        print("Real nested signatures: \(nested.count) separately verified candidates.")
    }
}
