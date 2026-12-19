import Foundation
import Security

public struct SigningInfo: Sendable {
    public enum Status: String, Sendable {
        case valid = "Valid"
        case adhoc = "Ad-hoc"
        case unsigned = "Unsigned"
        case invalid = "Invalid"
        case unknown = ""
    }

    public var status: Status
    public var statusDetail: String
    public var identifier: String?
    public var teamIdentifier: String?
    public var authorities: [String]
    public var isPlatformBinary: Bool
    public var isAppleSigned: Bool
    public var isNotarized: Bool
    public var hardenedRuntime: Bool
    public var flags: UInt32
    public var cdHash: String?
    public var format: String?
    public var signingDate: Date?
    public var entitlementsXML: String?
    public var entitlementKeys: [String]

    /// Leaf certificate common name, e.g. "Developer ID Application: Example Corp (ABCDE12345)".
    public var signer: String {
        if isPlatformBinary || authorities.first == "Software Signing" {
            return "Apple (platform)"
        }
        if status == .adhoc {
            return "Ad-hoc"
        }
        return authorities.first ?? ""
    }

    /// Organization extracted from the signing certificate.
    public var organization: String {
        if isAppleSigned {
            return "Apple Inc."
        }
        guard let leaf = authorities.first, let colon = leaf.firstIndex(of: ":") else {
            return ""
        }
        var org = leaf[leaf.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if let paren = org.range(of: " (", options: .backwards), org.hasSuffix(")") {
            org = String(org[..<paren.lowerBound])
        }
        return org
    }

    public var verificationSummary: String {
        switch status {
        case .valid:
            if isPlatformBinary { return "Valid (Apple platform)" }
            if isNotarized { return "Valid (notarized)" }
            return "Valid"
        case .invalid: return "Invalid: \(statusDetail)"
        default: return status.rawValue
        }
    }
}

public enum CodeSigning {
    /// Static (on-disk) inspection of a Mach-O or bundle. Can take some time for large binaries.
    public static func inspect(path: String, validate: Bool = true) -> SigningInfo {
        var info = SigningInfo(
            status: .unknown, statusDetail: "", identifier: nil, teamIdentifier: nil, authorities: [],
            isPlatformBinary: false, isAppleSigned: false, isNotarized: false, hardenedRuntime: false,
            flags: 0, cdHash: nil, format: nil, signingDate: nil, entitlementsXML: nil, entitlementKeys: [])
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else {
            info.status = .unknown
            return info
        }
        var cfInfo: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        if SecCodeCopySigningInformation(code, flags, &cfInfo) == errSecSuccess, let dict = cfInfo as? [String: Any] {
            info.identifier = dict[kSecCodeInfoIdentifier as String] as? String
            info.teamIdentifier = dict[kSecCodeInfoTeamIdentifier as String] as? String
            info.format = dict[kSecCodeInfoFormat as String] as? String
            info.signingDate = dict[kSecCodeInfoTimestamp as String] as? Date ?? dict[kSecCodeInfoTime as String] as? Date
            if let csFlags = dict[kSecCodeInfoFlags as String] as? NSNumber {
                info.flags = csFlags.uint32Value
                info.hardenedRuntime = info.flags & CodeSigningFlags.runtime != 0
            }
            if let hash = dict[kSecCodeInfoUnique as String] as? Data {
                info.cdHash = hash.map { String(format: "%02x", $0) }.joined()
            }
            if let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate] {
                info.authorities = certs.compactMap { SecCertificateCopySubjectSummary($0) as String? }
            }
            if let ents = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] {
                info.entitlementKeys = ents.keys.sorted()
                if let data = try? PropertyListSerialization.data(fromPropertyList: ents, format: .xml, options: 0) {
                    info.entitlementsXML = String(decoding: data, as: UTF8.self)
                }
            }
            if let platform = dict["platform-identifier"] as? NSNumber, platform.intValue != 0 {
                info.isPlatformBinary = true
            }
            if dict[kSecCodeInfoIdentifier as String] == nil {
                info.status = .unsigned
                return info
            }
        } else {
            info.status = .unsigned
            return info
        }

        info.isAppleSigned = info.isPlatformBinary || check(code, requirement: "anchor apple")
        if info.authorities.isEmpty {
            info.status = .adhoc
        }
        guard validate else {
            if info.status == .unknown { info.status = .valid }
            return info
        }
        var errors: Unmanaged<CFError>?
        // Validate the executable for the native architecture only; checking every slice of every
        // universal binary multiplied disk reads for no benefit to the running process.
        let validateFlags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        let rc = SecStaticCodeCheckValidityWithErrors(code, validateFlags, nil, &errors)
        if rc == errSecSuccess {
            if info.status != .adhoc {
                info.status = .valid
            }
            info.isNotarized = !info.isAppleSigned && check(code, requirement: "notarized")
        } else if rc == errSecCSUnsigned {
            info.status = .unsigned
        } else {
            info.status = .invalid
            let err = errors?.takeRetainedValue()
            info.statusDetail = err.map { CFErrorCopyDescription($0) as String } ?? "OSStatus \(rc)"
        }
        return info
    }

    /// Reads only the signing identity needed by the process filter, without building the full
    /// entitlements, certificate, validity, and notarization report.
    static func isAppleSigned(path: String) -> Bool? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return nil }
        var cfInfo: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        let status = SecCodeCopySigningInformation(code, flags, &cfInfo)
        guard status == errSecSuccess, let dict = cfInfo as? [String: Any] else {
            return status == errSecCSUnsigned ? false : nil
        }
        guard dict[kSecCodeInfoIdentifier as String] != nil else { return false }
        if let platform = dict["platform-identifier"] as? NSNumber, platform.intValue != 0 { return true }
        return check(code, requirement: "anchor apple")
    }

    private static func check(_ code: SecStaticCode, requirement text: String) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess, let req else {
            return false
        }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), req) == errSecSuccess
    }

    /// Dynamic validation of a running process' code.
    public static func validateRunning(pid: Int32) -> (valid: Bool, detail: String) {
        var code: SecCode?
        let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else {
            return (false, "Unable to obtain code object")
        }
        var errors: Unmanaged<CFError>?
        let rc = SecCodeCheckValidityWithErrors(code, [], nil, &errors)
        if rc == errSecSuccess {
            return (true, "Valid")
        }
        let err = errors?.takeRetainedValue()
        return (false, err.map { CFErrorCopyDescription($0) as String } ?? "OSStatus \(rc)")
    }
}

struct FailedAppleSigningCheck {
    var identity: SigningFileIdentity
    var retryAtUptimeNanoseconds: UInt64

    func permitsRetry(for identity: SigningFileIdentity, at uptimeNanoseconds: UInt64) -> Bool {
        self.identity != identity || uptimeNanoseconds >= retryAtUptimeNanoseconds
    }
}

/// Thread-safe caches of detailed signing results and lightweight Apple-signing decisions.
public final class SigningCache: @unchecked Sendable {
    public static let shared = SigningCache()
    public static let didUpdateNotification = Notification.Name("Procopticon.SigningCacheDidUpdate")

    private static let maxPendingAppleChecks = 512
    private static let maxFailedAppleChecks = 4_096
    private static let appleSigningRetryDelay: DispatchTimeInterval = .seconds(5)

    private let lock = NSLock()
    private var results: [String: SigningInfo] = [:]
    private var pending: Set<String> = []
    private var pendingApple: Set<String> = []
    private var failedApple: [String: FailedAppleSigningCheck] = [:]
    private var appleResults: PersistentAppleSigningCache
    private var appleCacheLoaded = false
    private var appleCacheNeedsPersist = false
    private let queue = DispatchQueue(label: "signing", qos: .background, attributes: .concurrent)
    private let persistenceQueue = DispatchQueue(label: "signing-cache-persistence", qos: .utility)
    private let semaphore = DispatchSemaphore(value: 2)
    private var notifyScheduled = false
    private var retryScheduled = false

    private static var cacheFileURL: URL? {
        guard let cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.procopticon"
        return cacheDirectory.appendingPathComponent("Procopticon", isDirectory: true)
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("apple-signing-v1.plist")
    }

    private init() {
        appleResults = PersistentAppleSigningCache(fileURL: nil)
        persistenceQueue.async { [self] in
            let cache = PersistentAppleSigningCache(fileURL: SigningCache.cacheFileURL)
            lock.lock()
            appleResults = cache
            appleCacheLoaded = true
            lock.unlock()
            scheduleUpdate()
        }
    }

    public func info(for path: String) -> SigningInfo? {
        lock.lock()
        defer { lock.unlock() }
        if let result = results[path] { return result }
        if !pending.contains(path) {
            pending.insert(path)
            queue.async { [self] in
                semaphore.wait()
                let info = CodeSigning.inspect(path: path)
                semaphore.signal()
                lock.lock()
                results[path] = info
                pending.remove(path)
                lock.unlock()
                scheduleUpdate()
            }
        }
        return nil
    }

    /// Returns a cached answer immediately, or schedules a lightweight check and returns nil.
    func appleSigned(for path: String) -> Bool? {
        guard !path.isEmpty, let identity = SigningFileIdentity.read(path: path) else { return nil }
        lock.lock()
        guard appleCacheLoaded else {
            lock.unlock()
            return nil
        }
        if let result = appleResults.result(for: path, identity: identity) {
            lock.unlock()
            return result
        }
        if let failedCheck = failedApple[path] {
            guard failedCheck.permitsRetry(for: identity, at: DispatchTime.now().uptimeNanoseconds) else {
                lock.unlock()
                scheduleRetry()
                return nil
            }
            failedApple.removeValue(forKey: path)
        }
        guard !pendingApple.contains(path), pendingApple.count < Self.maxPendingAppleChecks else {
            lock.unlock()
            return nil
        }
        pendingApple.insert(path)
        lock.unlock()

        queue.async { [self] in
            semaphore.wait()
            let result = CodeSigning.isAppleSigned(path: path)
            semaphore.signal()
            let currentIdentity = SigningFileIdentity.read(path: path)
            lock.lock()
            pendingApple.remove(path)
            let changed = currentIdentity != identity
            var shouldRetry = false
            if !changed {
                if let result {
                    appleResults.insert(result, for: path, identity: identity)
                    appleCacheNeedsPersist = true
                } else {
                    if failedApple.count >= Self.maxFailedAppleChecks {
                        failedApple.removeAll(keepingCapacity: true)
                    }
                    let retryAt = DispatchTime.now() + Self.appleSigningRetryDelay
                    failedApple[path] = FailedAppleSigningCheck(
                        identity: identity, retryAtUptimeNanoseconds: retryAt.uptimeNanoseconds)
                    shouldRetry = true
                }
            }
            lock.unlock()
            scheduleUpdate()
            if shouldRetry { scheduleRetry() }
        }
        return nil
    }

    public func cached(for path: String) -> SigningInfo? {
        lock.lock()
        defer { lock.unlock() }
        return results[path]
    }

    private func scheduleRetry() {
        lock.lock()
        guard !retryScheduled else {
            lock.unlock()
            return
        }
        retryScheduled = true
        lock.unlock()
        persistenceQueue.asyncAfter(deadline: .now() + Self.appleSigningRetryDelay) { [self] in
            lock.lock()
            retryScheduled = false
            lock.unlock()
            scheduleUpdate()
        }
    }

    private func scheduleUpdate() {
        lock.lock()
        guard !notifyScheduled else {
            lock.unlock()
            return
        }
        notifyScheduled = true
        lock.unlock()
        persistenceQueue.asyncAfter(deadline: .now() + 0.5) { [self] in
            lock.lock()
            let cacheToWrite = appleCacheNeedsPersist ? appleResults : nil
            appleCacheNeedsPersist = false
            notifyScheduled = false
            lock.unlock()
            if let cacheToWrite, let cacheFileURL = Self.cacheFileURL {
                // Cache persistence is advisory; a failed write only means the next launch rechecks.
                try? cacheToWrite.write(to: cacheFileURL)
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
            }
        }
    }
}
