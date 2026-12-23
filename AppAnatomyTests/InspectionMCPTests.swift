import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class InspectionMCPTests:XCTestCase {
    let scope=UpdateMonitorEvidence.Scope(digest:String(repeating:"a",count:64))
    func fixture() -> UpdateMonitorEvidence {
        .init(scope:scope,inspectedAt:Date(timeIntervalSince1970:1_800_000_000),version:"2.5",build:"25",
              components:.complete(Set((0..<30).map{.init(path:"Contents/MacOS/Worker\($0)",kind:"Executable")})),
              declarations:.complete([.init(component:".",category:"Microphone",key:"NSMicrophoneUsageDescription")]),
              signingCapabilities:.unavailable,launchd:.partial,localSignature:.valid)
    }
    func send(_ value:String,_ server:inout InspectionMCP)->[String:Any]? {server.receive(Data(value.utf8))}
    func errorCode(_ value:[String:Any]?)->Int? {(value?["error"] as? [String:Any])?["code"] as? Int}
    func ready(_ server:inout InspectionMCP,version:String="2025-11-25"){
        let initReply=send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"\(version)\",\"capabilities\":{},\"clientInfo\":{\"name\":\"fixture\",\"version\":\"1\"}}}",&server)
        XCTAssertNotNil(initReply?["result"])
        XCTAssertNil(send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}",&server))
    }
    func call(_ name:String,_ server:inout InspectionMCP,args:String="{}")->[String:Any]? {
        send("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"\(name)\",\"arguments\":\(args)}}",&server)
    }
    func evidence(_ reply:[String:Any]?)->[String:Any]? {
        ((reply?["result"] as? [String:Any])?["structuredContent"] as? [String:Any])?["evidence"] as? [String:Any]
    }

    func testReadOnlyCatalogAndStatefulHandshake() throws {
        var server=try InspectionMCP(evidence:fixture())
        XCTAssertEqual(errorCode(call("get_inspection_summary",&server)),-32000)
        ready(&server)
        let list=send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,&server)
        let tools=try XCTUnwrap((list?["result"] as? [String:Any])?["tools"] as? [[String:Any]])
        XCTAssertEqual(tools.compactMap{$0["name"] as? String},InspectionMCP.tools)
        XCTAssertTrue(tools.allSatisfy{($0["annotations"] as? [String:Bool])?["readOnlyHint"]==true})
        let summary=try XCTUnwrap(evidence(call("get_inspection_summary",&server)))
        XCTAssertEqual(summary["version"] as? String,"2.5")
        XCTAssertEqual((summary["actualPermissions"] as? [String:Any])?["state"] as? String,"unavailable")
        XCTAssertEqual((summary["observedNetworkEndpoints"] as? [String:Any])?["state"] as? String,"unavailable")
        XCTAssertEqual(errorCode(call("get_components",&server,args:#"{"path":"/Applications/Other.app"}"#)),-32602)
        XCTAssertEqual(errorCode(call("install",&server)),-32602)
        XCTAssertEqual(errorCode(send(#"{"jsonrpc":"2.0","id":3,"method":"resources/read","params":{"uri":"file:///private"}} "#,&server)),-32601)
    }

    func testPagesPartialAndPrivacyOnlyDeclared() throws {
        var server=try InspectionMCP(evidence:fixture());ready(&server)
        let page1=try XCTUnwrap(evidence(call("get_components",&server)))
        let page2=try XCTUnwrap(evidence(call("get_components",&server,args:#"{"offset":24}"#)))
        XCTAssertEqual(page1["nextOffset"] as? Int,24)
        XCTAssertEqual((page1["rows"] as? [[String:String]])?.count,24)
        XCTAssertEqual((page2["rows"] as? [[String:String]])?.count,6)
        XCTAssertNil(page2["nextOffset"])
        let privacy=try XCTUnwrap(evidence(call("get_privacy_declarations",&server)))
        XCTAssertEqual((privacy["rows"] as? [[String:String]])?.first?["category"],"Microphone")
        let jobs=try XCTUnwrap(evidence(call("get_bundled_launchd",&server)))
        XCTAssertEqual(jobs["state"] as? String,"partial");XCTAssertNil(jobs["rows"])
        XCTAssertNil(evidence(call("get_root_capabilities",&server))?["rows"])
        for bad in ["-1","1.5","true","4097"] {
            XCTAssertEqual(errorCode(call("get_components",&server,args:"{\"offset\":\(bad)}")),-32602)
        }
    }

    func testMalformedDuplicateAndOversizedMessagesFailClosed() throws {
        var server=try InspectionMCP(evidence:fixture());ready(&server)
        let invalid=[
            #"{"jsonrpc":"2.0","id":1,"id":2,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_components","arguments":{"offset":1,"offs\u0065t":2}}}"#,
            "{","{\"x\":\"\\q\"}",
            String(repeating:"[",count:26)+"0"+String(repeating:"]",count:26)
        ]
        for raw in invalid {XCTAssertEqual(errorCode(send(raw,&server)),-32700,raw)}
        XCTAssertEqual(errorCode(send("[1,2,3]",&server)),-32600)
        XCTAssertEqual(errorCode(send(#"{"jsonrpc":"2.0","id":true,"method":"ping"}"#,&server)),-32600)
        var framer=InspectionMCP.Framer()
        XCTAssertTrue(try framer.feed(Data("one".utf8)).isEmpty)
        XCTAssertEqual(try framer.feed(Data("\ntwo\npartial".utf8)).map{String(decoding:$0,as:UTF8.self)},["one","two"])
        XCTAssertEqual(try framer.feed(Data("\n".utf8)),[Data("partial".utf8)])
        XCTAssertThrowsError(try framer.feed(Data(repeating:65,count:InspectionMCP.maximumLine+1)))
    }

    func testNoScopeOrPrivateValuesAndOldProtocolTextOnly() throws {
        var server=try InspectionMCP(evidence:fixture());ready(&server,version:"2024-11-05")
        let reply=try XCTUnwrap(call("get_inspection_summary",&server))
        let result=try XCTUnwrap(reply["result"] as? [String:Any])
        XCTAssertNil(result["structuredContent"])
        let text=try XCTUnwrap((result["content"] as? [[String:String]])?.first?["text"])
        XCTAssertFalse(text.contains(scope.digest))
        XCTAssertFalse(text.contains("/Users/"));XCTAssertFalse(text.contains("rawEntitlements"))
        var invalid=fixture();invalid.nestedCode = .complete([.init(path:"/outside",kind:"Executable",fingerprint:String(repeating:"f",count:64))])
        XCTAssertThrowsError(try InspectionMCP(evidence:invalid))
    }
}
