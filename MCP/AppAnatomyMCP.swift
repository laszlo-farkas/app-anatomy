import Foundation
import Darwin

/// Explicitly select a single installed app at process launch. Capture one
/// offline signed snapshot, then serve only immutable evidence over stdio.
/// No preferences, enrollment, histories, runtime monitoring or networking.
@main struct AppAnatomyMCP {
    static func main() async {
        let args=Array(CommandLine.arguments.dropFirst())
        guard args.count==2,args[0]=="--app",LaunchdDeclaration.validPath(args[1],absolute:true) else {
            fail("Usage: AppAnatomyMCP --app /absolute/path/to/Selected.app")
        }
        let selected=URL(fileURLWithPath:args[1],isDirectory:true).standardizedFileURL
        let stillApproved: @Sendable ()->Bool = {true}
        guard
              selected.resolvingSymlinksInPath().path==selected.path,
              selected.pathExtension.lowercased()=="app",
              case .valid(let signed)=UpdateMonitorCapture.verifyOffline(selected),
              let subject=BundleDownloadProvenance.Subject.installed(selected,report:selected,analysis:selected,
                  downloaded:false,inspectionDate:Date()),
              let approval=UpdateMonitorCapture.approve(subject:subject,reviewedVersion:signed.version,reviewedBuild:signed.build,
                  reviewedSignature:signed.summary(at:Date()),explicitlyApproved:true),
              case .accepted(let evidence)=await UpdateMonitorCapture.capture(approval,stillApproved:stillApproved),
              var server=try? InspectionMCP(evidence:evidence) else {
            fail("The selected signed application could not be inspected locally. No evidence was shared.")
        }
        var framer=InspectionMCP.Framer()
        do {
            // POSIX pipe reads return available bytes without waiting for
            // an 8 KiB buffer or EOF; interactive MCP clients wait for each
            // JSON-RPC response before sending the next request.
            var buffer=[UInt8](repeating:0,count:8192)
            while true {
                let received=buffer.withUnsafeMutableBytes {raw in Darwin.read(STDIN_FILENO,raw.baseAddress,raw.count)}
                if received==0 {break}
                if received<0 {
                    if errno==EINTR {continue}
                    throw CocoaError(.fileReadUnknown)
                }
                for line in try framer.feed(Data(buffer.prefix(received))) {
                    if let response=server.receive(line) {
                        var output=try JSONSerialization.data(withJSONObject:response,options:[.sortedKeys,.withoutEscapingSlashes])
                        output.append(10)
                        try FileHandle.standardOutput.write(contentsOf:output)
                    }
                }
            }
        } catch {fail("The MCP stdio session ended after invalid or oversized input.")}
    }
    static func fail(_ message:String)->Never {
        FileHandle.standardError.write(Data((message+"\n").utf8));exit(1)
    }
}
