import Foundation
import os
import Security

public protocol SecretStore: Sendable {
    func read(_ account: String) throws -> Data?
    func write(_ data: Data?, _ account: String) throws
}

public struct KeychainError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String { SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)" }
}

/// The login Keychain. macOS can stop a read to ask the user, so call it away from the main thread.
public struct KeychainStore: SecretStore {
    public let service: String
    public let label: String

    public init(service: String, label: String) {
        self.service = service
        self.label = label
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KeychainError(status: status) }
        return data
    }

    public func write(_ data: Data?, _ account: String) throws {
        guard let data else {
            let status = SecItemDelete(query(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        // Update first: the old value survives if the new one can't be saved.
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

public final class MemoryStore: SecretStore {
    private let items = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])
    public init() {}
    public func read(_ account: String) throws -> Data? { items.withLock { $0[account] } }
    public func write(_ data: Data?, _ account: String) throws { items.withLock { $0[account] = data } }
}

/// Runs slow or blocking work on a thread of its own. Swift's shared threads are few, and all tasks need them.
public func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}

/// Reads each destination's secrets once and keeps them in memory, off the main thread.
public actor Vault {
    private let store: SecretStore
    private var cache: [UUID: DestinationSecrets] = [:]
    private static let tokenAccount = "api-token"

    public init(store: SecretStore) { self.store = store }

    public func secrets(for destination: Destination) async throws -> DestinationSecrets {
        if let hit = cache[destination.id] { return hit }
        let store = store, account = destination.id.uuidString
        let found = try await blocking { try store.read(account).map { try JSONDecoder().decode(DestinationSecrets.self, from: $0) } }
        // Saved while the Keychain was answering: the new value wins.
        if let hit = cache[destination.id] { return hit }
        let secrets = found ?? DestinationSecrets()
        cache[destination.id] = secrets
        return secrets
    }

    public func save(_ secrets: DestinationSecrets?, for id: UUID) async throws {
        let store = store, account = id.uuidString
        let data = try secrets.flatMap { $0.isEmpty ? nil : try JSONEncoder().encode($0) }
        try await blocking { try store.write(data, account) }
        cache[id] = secrets
    }

    /// The local API's bearer token, made on first use.
    public func apiToken() async throws -> String {
        let store = store
        if let data = try await blocking({ try store.read(Self.tokenAccount) }), data.count >= 32 { return String(decoding: data, as: UTF8.self) }
        return try await newAPIToken()
    }

    public func newAPIToken() async throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let store = store
        try await blocking { try store.write(Data(token.utf8), Self.tokenAccount) }
        return token
    }
}
