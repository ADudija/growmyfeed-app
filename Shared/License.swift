import Foundation

/// Seats per key. Must match the activation limit of the Dodo product.
public let licenseMaxMacs = 2

public struct LicensedMac: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isThisMac: Bool

    public init(id: String, name: String, isThisMac: Bool = false) {
        self.id = id
        self.name = name
        self.isThisMac = isThisMac
    }
}

public enum LicenseState: Equatable, Sendable {
    case none
    case activated(key: String, macs: [LicensedMac])
    case wrongKey(key: String)
    case tooManyMacs(key: String, macs: [LicensedMac])
    /// The license server could not be reached, so nothing is known about the key yet.
    case offline(key: String)

    public var isActivated: Bool {
        if case .activated = self { return true }
        return false
    }
}

/// What the license server says about a Mac that was activated before.
public enum LicenseCheck: Equatable, Sendable {
    case valid
    /// The key was revoked or refunded, or this Mac was removed from it.
    case invalid
    /// No answer (offline, server trouble).
    case unreachable
}

public protocol LicenseService: Sendable {
    func activate(key: String) async -> LicenseState
    /// Frees another Mac, then activates this one.
    func deactivate(macID: String, forKey key: String) async -> LicenseState
    /// Asks whether this Mac's activation still stands.
    func validate(key: String, instanceID: String) async -> LicenseCheck
    /// Frees this Mac's seat (best effort).
    /// True when the seat is free (or already gone), so callers can retry on false.
    func release(key: String, instanceID: String) async -> Bool
}

/// When to ask again, and what an answer means for the stored license.
public enum LicenseRecheck {
    public static let interval: TimeInterval = 24 * 3600
    public static let grace: TimeInterval = 14 * 24 * 3600

    public enum Outcome: Equatable, Sendable {
        case confirmed, revoked, offlineKeep, offlineExpired
    }

    public static func isDue(lastValid: Date?, now: Date) -> Bool {
        guard let last = lastValid else { return true }
        return now.timeIntervalSince(last) >= interval || last > now
    }

    public static func outcome(_ check: LicenseCheck, lastValid: Date?, now: Date) -> Outcome {
        switch check {
        case .valid: return .confirmed
        case .invalid: return .revoked
        case .unreachable:
            guard let last = lastValid else { return .offlineExpired }
            // A clock set behind the last check proves nothing, so it never locks anyone out.
            return last > now || now.timeIntervalSince(last) < grace ? .offlineKeep : .offlineExpired
        }
    }
}

/// Real license keys, sold through Dodo Payments. The three endpoints are public (no API key).
public struct DodoLicenseService: LicenseService {
    /// One switch for test vs live mode: Debug builds talk to Dodo's test mode, releases to live.
    #if DEBUG
    public static let baseURL = "https://test.dodopayments.com"
    #else
    public static let baseURL = "https://live.dodopayments.com"
    #endif

    private let transport: HTTPTransport
    private let base: String
    private let macName: String
    private let fake: FakeLicenseService

    public init(macName: String = "This Mac", transport: HTTPTransport = URLSessionTransport(), base: String = DodoLicenseService.baseURL) {
        self.macName = macName
        self.transport = transport
        self.base = base
        self.fake = FakeLicenseService(thisMacName: macName)
    }

    static func clean(_ key: String) -> String { key.filter { !$0.isWhitespace } }

    private func isFake(_ key: String) -> Bool {
        FakeLicenseService.testKeysAllowed && [FakeLicenseService.goodKey, FakeLicenseService.fullKey].contains(FakeLicenseService.normalize(key))
    }

    private func post(_ path: String, _ body: [String: String]) async -> (Data, Int)? {
        guard let url = URL(string: base + path), let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        return try? await transport.send(r)
    }

    public func activate(key raw: String) async -> LicenseState {
        let key = Self.clean(raw)
        if isFake(key) { return await fake.activate(key: key) }
        guard !key.isEmpty else { return .wrongKey(key: key) }
        guard let (data, status) = await post("/licenses/activate", ["license_key": key, "name": macName]) else { return .offline(key: key) }
        switch status {
        case 200, 201:
            guard let id = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? String, !id.isEmpty else { return .offline(key: key) }
            return .activated(key: key, macs: [LicensedMac(id: id, name: macName, isThisMac: true)])
        case 403, 404: return .wrongKey(key: key)
        // Dodo does not list the other Macs without a secret key, so none are shown.
        case 422: return .tooManyMacs(key: key, macs: [])
        default: return .offline(key: key)
        }
    }

    public func deactivate(macID: String, forKey key: String) async -> LicenseState {
        let k = Self.clean(key)
        if isFake(k) { return await fake.deactivate(macID: macID, forKey: k) }
        return await activate(key: k)
    }

    public func validate(key raw: String, instanceID: String) async -> LicenseCheck {
        let key = Self.clean(raw)
        if isFake(key) { return .valid }
        guard let (data, status) = await post("/licenses/validate", ["license_key": key, "license_key_instance_id": instanceID]) else { return .unreachable }
        switch status {
        case 200:
            guard let valid = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["valid"] as? Bool else { return .unreachable }
            return valid ? .valid : .invalid
        case 403, 404: return .invalid
        default: return .unreachable
        }
    }

    public func release(key raw: String, instanceID: String) async -> Bool {
        let key = Self.clean(raw)
        if isFake(key) { return true }
        guard let (_, status) = await post("/licenses/deactivate", ["license_key": key, "license_key_instance_id": instanceID]) else { return false }
        return (200..<300).contains(status) || status == 404
    }
}

/// Offline stand-in: `GMF-TEST-TEST-TEST` activates, `GMF-FULL-FULL-FULL` shows the "too many Macs" state,
/// anything else is a wrong key.
public struct FakeLicenseService: LicenseService {
    public static let goodKey = "GMF-TEST-TEST-TEST"
    /// The test key only unlocks Debug builds; a released app never accepts it.
    #if DEBUG
    public static let testKeysAllowed = true
    #else
    public static let testKeysAllowed = false
    #endif
    public static let fullKey = "GMF-FULL-FULL-FULL"
    public static let maxMacs = licenseMaxMacs

    private let otherMacs: [LicensedMac]
    private let thisMac: LicensedMac

    public init(thisMacName: String = "This Mac") {
        thisMac = LicensedMac(id: "this", name: thisMacName, isThisMac: true)
        otherMacs = [LicensedMac(id: "imac", name: "Studio iMac"), LicensedMac(id: "air", name: "Old MacBook Air")]
    }

    static func normalize(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    public func activate(key: String) async -> LicenseState {
        let k = Self.normalize(key)
        switch k {
        case Self.goodKey where Self.testKeysAllowed: return .activated(key: k, macs: [thisMac])
        case Self.fullKey: return .tooManyMacs(key: k, macs: otherMacs)
        default: return .wrongKey(key: k)
        }
    }

    public func validate(key: String, instanceID: String) async -> LicenseCheck { .valid }
    public func release(key: String, instanceID: String) async -> Bool { true }

    public func deactivate(macID: String, forKey key: String) async -> LicenseState {
        let k = Self.normalize(key)
        guard k == Self.fullKey else { return .wrongKey(key: k) }
        let left = otherMacs.filter { $0.id != macID }
        return left.count < Self.maxMacs ? .activated(key: k, macs: left + [thisMac]) : .tooManyMacs(key: k, macs: left)
    }
}

/// Keeps what a person types or pastes forgiving: no spaces or line breaks, case untouched.
public enum LicenseKeyFormat {
    public static func format(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace }
    }

    public static func isComplete(_ key: String) -> Bool { key.count >= 8 }
}
