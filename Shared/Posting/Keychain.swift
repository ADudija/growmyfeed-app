import Foundation
import Security

/// Where tokens and keys live. The real one is the macOS Keychain; tests use memory.
public protocol SecretStore: Sendable {
    func get(_ key: String) -> String?
    func set(_ value: String?, for key: String) throws
}

public struct KeychainStore: SecretStore {
    public static let service = "app.growmyfeed"
    public init() {}

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: key]
    }

    public func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ value: String?, for key: String) throws {
        guard let value, !value.isEmpty else { SecItemDelete(query(key) as CFDictionary); return }
        let data = Data(value.utf8)
        try Self.upsert(
            update: { SecItemUpdate(query(key) as CFDictionary, [kSecValueData as String: data] as CFDictionary) },
            add: {
                var q = query(key)
                q[kSecValueData as String] = data
                q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                return SecItemAdd(q as CFDictionary, nil)
            })
    }

    /// Update in place; add only when there is nothing to update. The old value is never deleted first, so a failure keeps it.
    static func upsert(update: () -> OSStatus, add: () -> OSStatus) throws {
        var status = update()
        if status == errSecItemNotFound { status = add() }
        guard status == errSecSuccess else { throw PostingError.api("The Keychain refused to save it (error \(status)).") }
    }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func get(_ key: String) -> String? { lock.withLock { values[key] } }
    public func set(_ value: String?, for key: String) throws { lock.withLock { values[key] = value } }
}
