import Foundation
import RigModel
import Security
import Synchronization

/// What the phone keeps after pairing. It holds the token, so it is stored whole in the Keychain.
public struct RemotePairing: Sendable, Equatable {
    public var code: PairingCode
    public var pairedAt: Date

    public init(code: PairingCode, pairedAt: Date) {
        self.code = code
        self.pairedAt = pairedAt
    }
}

/// Stored as the pairing link, so the Keychain item reads back through the same checks as a scanned code.
extension RemotePairing: Codable {
    private enum CodingKeys: String, CodingKey { case link, pairedAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try PairingCode(parsing: c.decode(String.self, forKey: .link))
        pairedAt = try c.decode(Date.self, forKey: .pairedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(code.url.absoluteString, forKey: .link)
        try c.encode(pairedAt, forKey: .pairedAt)
    }
}

/// Leaves the token out of `print`, `debugPrint` and `dump`.
extension RemotePairing: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "RemotePairing(\(code), paired \(pairedAt))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["code": code, "pairedAt": pairedAt]) }
}

public protocol PairingStore: Sendable {
    func load() throws -> RemotePairing?
    func save(_ pairing: RemotePairing) throws
    func delete() throws
}

/// One generic-password item, readable after the first unlock and never synced or restored to another device.
public struct KeychainPairingStore: PairingStore {
    public var service: String
    /// The slot. `pairing` is the one item phones kept before multi-Mac pairing.
    public var account: String

    public init(service: String = "dev.openrig.Remote.pairing", account: String = "pairing") {
        self.service = service
        self.account = account
    }

    public struct Failure: Error, Equatable { public var status: OSStatus }

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    public func load() throws -> RemotePairing? {
        var q = query
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(RemotePairing.self, from: data)
    }

    /// Updates the item in place, so a failed save leaves the old pairing readable. Adds it the first time.
    public func save(_ pairing: RemotePairing) throws {
        let fields: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(pairing),
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(fields) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// For tests and previews.
public final class MemoryPairingStore: PairingStore {
    private let stored: Mutex<RemotePairing?>

    public init(_ pairing: RemotePairing? = nil) { stored = Mutex(pairing) }

    public func load() throws -> RemotePairing? { stored.withLock { $0 } }
    public func save(_ pairing: RemotePairing) throws { stored.withLock { $0 = pairing } }
    public func delete() throws { stored.withLock { $0 = nil } }
}

/// Every paired Mac's pairing, one store per slot.
public protocol PairingVault: Sendable {
    /// The slots that hold a pairing.
    func slots() throws -> [String]
    func store(slot: String) -> any PairingStore
}

/// One Keychain item per Mac, all under one service. Saving one Mac never rewrites another's token.
public struct KeychainPairingVault: PairingVault {
    public var service: String

    public init(service: String = "dev.openrig.Remote.pairing") { self.service = service }

    public func slots() throws -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let list = items as? [[String: Any]] else {
            throw KeychainPairingStore.Failure(status: status)
        }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    public func store(slot: String) -> any PairingStore { KeychainPairingStore(service: service, account: slot) }
}

/// For tests and previews.
public final class MemoryPairingVault: PairingVault {
    private let stores = Mutex<[String: MemoryPairingStore]>([:])

    public init(_ pairings: [String: RemotePairing] = [:]) {
        stores.withLock { $0 = pairings.mapValues { MemoryPairingStore($0) } }
    }

    public func slots() throws -> [String] {
        stores.withLock { $0.filter { (try? $0.value.load()) != nil }.keys.sorted() }
    }

    public func store(slot: String) -> any PairingStore {
        stores.withLock { stores in
            if let store = stores[slot] { return store }
            let store = MemoryPairingStore()
            stores[slot] = store
            return store
        }
    }
}
