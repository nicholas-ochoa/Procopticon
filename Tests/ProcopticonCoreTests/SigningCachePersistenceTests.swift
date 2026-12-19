import Darwin
import XCTest
@testable import ProcopticonCore

final class SigningCachePersistenceTests: XCTestCase {
    func testAppleSigningDecisionRejectsContentChangedWithRestoredModificationTime() throws {
        let directory = try makeProjectLocalDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("fixture")
        try Data("first executable".utf8).write(to: executable)
        let identity = try XCTUnwrap(SigningFileIdentity.read(path: executable.path))
        let cacheFile = directory.appendingPathComponent("apple-signing.plist")

        var cache = PersistentAppleSigningCache(fileURL: nil)
        cache.insert(true, for: executable.path, identity: identity, now: Date(timeIntervalSince1970: 10))
        try cache.write(to: cacheFile)
        var restored = PersistentAppleSigningCache(fileURL: cacheFile)
        XCTAssertEqual(restored.result(for: executable.path, identity: identity), true)

        let writer = try FileHandle(forWritingTo: executable)
        try writer.write(contentsOf: Data("other executable".utf8))
        try writer.close()
        var times = [
            timespec(tv_sec: 0, tv_nsec: 0),
            timespec(tv_sec: Int(identity.modifiedSeconds), tv_nsec: Int(identity.modifiedNanoseconds))
        ]
        let setTimesResult = times.withUnsafeBufferPointer { buffer -> Int32 in
            guard let baseAddress = buffer.baseAddress else { return -1 }
            return executable.path.withCString { Darwin.utimensat(AT_FDCWD, $0, baseAddress, 0) }
        }
        XCTAssertEqual(setTimesResult, 0)
        let changedIdentity = try XCTUnwrap(SigningFileIdentity.read(path: executable.path))

        XCTAssertEqual(changedIdentity.inode, identity.inode)
        XCTAssertEqual(changedIdentity.size, identity.size)
        XCTAssertEqual(changedIdentity.modifiedSeconds, identity.modifiedSeconds)
        XCTAssertEqual(changedIdentity.modifiedNanoseconds, identity.modifiedNanoseconds)
        XCTAssertTrue(changedIdentity.changedSeconds != identity.changedSeconds
                      || changedIdentity.changedNanoseconds != identity.changedNanoseconds)
        XCTAssertNil(restored.result(for: executable.path, identity: changedIdentity))
    }

    func testCacheEvictsLeastRecentlyUsedEntryAtItsCapacity() {
        var cache = PersistentAppleSigningCache(fileURL: nil, capacity: 2)
        let identity = SigningFileIdentity(device: 1, inode: 2, size: 3, modifiedSeconds: 4,
                                           modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 7)
        cache.insert(false, for: "/first", identity: identity, now: Date(timeIntervalSince1970: 1))
        cache.insert(true, for: "/second", identity: identity, now: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(cache.result(for: "/first", identity: identity, now: Date(timeIntervalSince1970: 3)), false)
        cache.insert(false, for: "/third", identity: identity, now: Date(timeIntervalSince1970: 4))

        XCTAssertEqual(cache.result(for: "/first", identity: identity), false)
        XCTAssertNil(cache.result(for: "/second", identity: identity))
        XCTAssertEqual(cache.result(for: "/third", identity: identity), false)
    }

    func testFailedAppleSigningCheckRetriesAfterDeadlineOrIdentityChange() {
        let identity = SigningFileIdentity(device: 1, inode: 2, size: 3, modifiedSeconds: 4,
                                           modifiedNanoseconds: 5, changedSeconds: 6, changedNanoseconds: 7)
        let failed = FailedAppleSigningCheck(identity: identity, retryAtUptimeNanoseconds: 100)
        XCTAssertFalse(failed.permitsRetry(for: identity, at: 99))
        XCTAssertTrue(failed.permitsRetry(for: identity, at: 100))

        var changedIdentity = identity
        changedIdentity.changedNanoseconds += 1
        XCTAssertTrue(failed.permitsRetry(for: changedIdentity, at: 99))
    }

    private func makeProjectLocalDirectory() throws -> URL {
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let directory = project.appendingPathComponent(".build/ProcopticonCoreTests/SigningCache-\(UUID().uuidString)",
                                                       isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
