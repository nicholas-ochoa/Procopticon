import Darwin
import Foundation

struct SigningFileIdentity: Codable, Equatable {
    var device: Int64
    var inode: UInt64
    var size: UInt64
    var modifiedSeconds: Int64
    var modifiedNanoseconds: Int64
    var changedSeconds: Int64
    var changedNanoseconds: Int64

    static func read(path: String) -> SigningFileIdentity? {
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        var info = stat()
        guard resolvedPath.withCString({ Darwin.fstatat(AT_FDCWD, $0, &info, 0) }) == 0,
              info.st_size >= 0 else { return nil }
        return SigningFileIdentity(device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: UInt64(info.st_size),
                                   modifiedSeconds: Int64(info.st_mtimespec.tv_sec),
                                   modifiedNanoseconds: Int64(info.st_mtimespec.tv_nsec),
                                   changedSeconds: Int64(info.st_ctimespec.tv_sec),
                                   changedNanoseconds: Int64(info.st_ctimespec.tv_nsec))
    }
}

/// Persistent, bounded Apple-signing decisions. File identity prevents a replaced executable at
/// the same path from inheriting its predecessor's result.
struct PersistentAppleSigningCache {
    static let defaultCapacity = 4_096
    static let maximumFileSize = 4 * 1_024 * 1_024

    private static let version = 1

    private struct Entry: Codable {
        var identity: SigningFileIdentity
        var isAppleSigned: Bool
        var lastUsed: Date
    }

    private struct DiskImage: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    private var entries: [String: Entry]
    private let capacity: Int

    init(fileURL: URL?, capacity: Int = Self.defaultCapacity) {
        self.capacity = max(1, capacity)
        self.entries = Self.readEntries(from: fileURL)
        trim()
    }

    mutating func result(for path: String, identity: SigningFileIdentity, now: Date = Date()) -> Bool? {
        guard var entry = entries[path] else { return nil }
        guard entry.identity == identity else {
            entries.removeValue(forKey: path)
            return nil
        }
        entry.lastUsed = now
        entries[path] = entry
        return entry.isAppleSigned
    }

    mutating func insert(_ isAppleSigned: Bool, for path: String, identity: SigningFileIdentity,
                         now: Date = Date()) {
        entries[path] = Entry(identity: identity, isAppleSigned: isAppleSigned, lastUsed: now)
        trim()
    }

    func write(to fileURL: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(DiskImage(version: Self.version, entries: entries))
        guard data.count <= Self.maximumFileSize else { throw CocoaError(.fileWriteOutOfSpace) }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    private static func readEntries(from fileURL: URL?) -> [String: Entry] {
        guard let fileURL else { return [:] }
        do {
            let handle = try FileHandle(forReadingFrom: fileURL)
            defer { try? handle.close() }
            guard let data = try handle.read(upToCount: maximumFileSize + 1),
                  data.count <= maximumFileSize,
                  let image = try? PropertyListDecoder().decode(DiskImage.self, from: data),
                  image.version == version else { return [:] }
            return image.entries
        } catch {
            return [:]
        }
    }

    private mutating func trim() {
        guard entries.count > capacity else { return }
        let removeCount = entries.count - capacity
        let oldest = entries.sorted {
            $0.value.lastUsed == $1.value.lastUsed ? $0.key < $1.key : $0.value.lastUsed < $1.value.lastUsed
        }.prefix(removeCount)
        for entry in oldest {
            entries.removeValue(forKey: entry.key)
        }
    }
}
