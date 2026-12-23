import Foundation
import XCTest
#if canImport(AnatomyCore)
@testable import AnatomyCore
#else
@testable import App_Anatomy
#endif

final class LocalObservationAtomicReadTests:XCTestCase {
    final class OneShot:@unchecked Sendable {
        private let lock=NSLock()
        private var done=false
        func take()->Bool {lock.lock();defer{lock.unlock()};if done{return false};done=true;return true}
    }
    func testReadDescriptorUnlinkedByCooperatingAtomicReplacementRetriesExactSafeName() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("aa-atomic-read-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        let directory=root.appendingPathComponent("store")
        func store(_ hook:@escaping @Sendable ()->Void={}) -> LocalObservationSnapshotFile<Int> {
            .init(directory:directory,maximumEncodedBytes:1024,empty:{0},
                  decode:{try JSONDecoder().decode(Int.self,from:$0)},encode:{try JSONEncoder().encode($0)},afterReadOpen:hook)
        }
        let writer=store()
        _=try writer.transaction(create:true){value in value=1;return((),true)}
        let once=OneShot()
        let reader=store {
            guard once.take() else{return}
            do {_=try writer.transaction(create:false){value in value=2;return((),true)}}
            catch{XCTFail("cooperating replacement: \(error)")}
        }
        XCTAssertEqual(try reader.load(),2)
        XCTAssertEqual(try writer.load(),2)
    }
    func testUnlinkedDescriptorWithoutSafeReplacementRefuses() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("aa-atomic-read-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        let directory=root.appendingPathComponent("store")
        let writer=LocalObservationSnapshotFile<Int>(directory:directory,maximumEncodedBytes:1024,empty:{0},
             decode:{try JSONDecoder().decode(Int.self,from:$0)},encode:{try JSONEncoder().encode($0)})
        _=try writer.transaction(create:true){value in value=1;return((),true)}
        let reader=LocalObservationSnapshotFile<Int>(directory:directory,maximumEncodedBytes:1024,empty:{0},
             decode:{try JSONDecoder().decode(Int.self,from:$0)},encode:{try JSONEncoder().encode($0)},afterReadOpen:{
                try? FileManager.default.removeItem(at:directory.appendingPathComponent("observations.json"))
             })
        XCTAssertThrowsError(try reader.load()){XCTAssertEqual($0 as? LocalObservationStoreError,.unsafeLocation)}
    }
}
