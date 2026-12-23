import CryptoKit
import Darwin
import Foundation
import Security

/// Bounded, separately inspected nested code identity. This is not a hash
/// of every file or architecture and does not infer a signer or capabilities
/// from the outer bundle. No trust service, network or code execution.
enum UpdateMonitorNestedCode {
    typealias Row = UpdateMonitorEvidence.NestedCode
    static let maximum = 32
    static func eligible(_ type: BundleComponentType) -> Bool {
        switch type {
        case .executable,.dynamicLibrary,.framework,.xpcService,.appExtension,.plugin,.helperApplication,.loginItem:true
        default:false
        }
    }

    static func scan(report: AnatomyReport, bundle: BundleAnatomy,
                     stillApproved: () -> Bool) -> UpdateMonitorEvidence.Section<Row> {
        guard stillApproved(), !Task.isCancelled,
              report.root.url.path==bundle.url.path,report.inspectedAt==bundle.inspectedAt else{return .unavailable}
        let candidates=bundle.components.filter{eligible($0.type)}
        guard !bundle.componentInventoryPartial,bundle.health == .complete,report.issues.isEmpty,bundle.issues.isEmpty,
              candidates.count<=maximum,Set(candidates.map(\.id)).count==candidates.count else{return .partial}
        let start=ContinuousClock.now
        var rows=Set<Row>()
        for candidate in candidates {
            guard stillApproved(),!Task.isCancelled,ContinuousClock.now-start < .seconds(10) else{return .partial}
            let path=candidate.id
            guard LaunchdDeclaration.validPath(path,absolute:false),
                  candidate.url.isFileURL,
                  candidate.url.standardizedFileURL.path==URL(fileURLWithPath:report.root.url.path+"/"+path).standardizedFileURL.path,
                  let fingerprint=verify(relative:path,root:report.root.url,directory:candidate.type.isBundle) else{return .partial}
            rows.insert(.init(path:path,kind:candidate.type.rawValue,fingerprint:fingerprint))
        }
        guard stillApproved(),!Task.isCancelled else{return .unavailable}
        return .complete(rows)
    }

    /// Keep a no-follow descriptor chain open, check it again after Security
    /// reads the named code. Parent root verification independently brackets
    /// the complete scan. This does not claim resistance to a hostile same-UID
    /// process replacing and restoring a path within an API call.
    static func verify(relative:String,root:URL,directory:Bool) -> String? {
        guard LaunchdDeclaration.validPath(relative,absolute:false),root.isFileURL,
              root.resolvingSymlinksInPath().path==root.path,!Task.isCancelled else{return nil}
        let parts=relative.split(separator:"/").map(String.init)
        guard (1...64).contains(parts.count) else{return nil}
        var fds:[Int32]=[], ids:[stat]=[]
        defer {for fd in fds.reversed(){close(fd)}}
        let flags=O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC
        let first=open(root.path,flags|O_DIRECTORY)
        guard first>=0 else{return nil}
        fds.append(first);var initial=stat()
        guard fstat(first,&initial)==0,initial.st_mode&S_IFMT==S_IFDIR else{return nil}
        ids.append(initial)
        for (index,part) in parts.enumerated() {
            let wantsDirectory=index<parts.count-1 || directory
            var original=stat(),opened=stat()
            guard fstatat(fds.last!,part,&original,AT_SYMLINK_NOFOLLOW)==0,
                  original.st_mode&S_IFMT == (wantsDirectory ? S_IFDIR:S_IFREG),
                  wantsDirectory || original.st_nlink==1 else{return nil}
            let child=openat(fds.last!,part,flags|(wantsDirectory ? O_DIRECTORY:0))
            guard child>=0 else{return nil}
            fds.append(child)
            guard fstat(child,&opened)==0,BundleDownloadProvenance.sameIdentity(original,opened),
                  wantsDirectory || opened.st_nlink==1 else{return nil}
            ids.append(opened)
        }
        let url=URL(fileURLWithPath:root.path+"/"+relative,isDirectory:directory)
        guard url.resolvingSymlinksInPath().path==url.path else{return nil}
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL,[],&code)==errSecSuccess,let code else{return nil}
        let validation=SecCSFlags(rawValue:kSecCSCheckAllArchitectures|kSecCSCheckNestedCode|SecCSFlags.noNetworkAccess.rawValue)
        guard SecStaticCodeCheckValidity(code,validation,nil)==errSecSuccess,!Task.isCancelled else{return nil}
        var raw:CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&raw)==errSecSuccess,
              let info=raw as? [String:Any],
              let flags=(info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value,
              flags & SecCodeSignatureFlags.adhoc.rawValue==0,
              let unique=info[kSecCodeInfoUnique as String] as? Data,
              let hashes=info[kSecCodeInfoCdHashes as String] as? [Data],
              let fingerprint=digest(unique:unique,hashes:hashes) else{return nil}
        var named=stat()
        guard lstat(root.path,&named)==0,BundleDownloadProvenance.sameIdentity(ids[0],named),
              url.resolvingSymlinksInPath().path==url.path else{return nil}
        for index in fds.indices {
            var current=stat()
            guard fstat(fds[index],&current)==0,BundleDownloadProvenance.sameIdentity(ids[index],current) else{return nil}
            if index>0 {
                guard fstatat(fds[index-1],parts[index-1],&named,AT_SYMLINK_NOFOLLOW)==0,
                      BundleDownloadProvenance.sameIdentity(ids[index],named) else{return nil}
            }
        }
        return fingerprint
    }

    static func digest(unique:Data,hashes:[Data])->String? {
        guard (1...64).contains(unique.count),(1...16).contains(hashes.count),
              hashes.allSatisfy({(1...64).contains($0.count)}) else{return nil}
        var data=Data("app-anatomy-nested-signature-v1".utf8)
        data.append(UInt8(unique.count));data.append(unique)
        let sorted=Set(hashes).sorted{$0.lexicographicallyPrecedes($1)}
        data.append(UInt8(sorted.count))
        for value in sorted{data.append(UInt8(value.count));data.append(value)}
        return SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
}
