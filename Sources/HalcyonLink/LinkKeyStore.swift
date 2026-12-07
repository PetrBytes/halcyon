import CryptoKit
import Foundation
import Security

/// A PC this Mac has paired with.
public struct PairedPC: Codable, Identifiable, Equatable, Sendable {
    /// The PC's identity public key (X9.63, 65 bytes).
    public let publicKey: Data
    public var name: String
    /// Where it was last reached, used when Bonjour can't find it.
    public var lastHost: String?
    public var lastPort: UInt16?
    public let pairedAt: Date

    public var id: String { fingerprint }
    public var fingerprint: String { LinkCrypto.fingerprint(publicKey) }
}

/// This Mac's identity key: in the Secure Enclave when the Mac allows it, otherwise a
/// software key kept in the Keychain.
public enum LinkIdentity {
    case secureEnclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
    case software(P256.KeyAgreement.PrivateKey)

    public var publicKey: P256.KeyAgreement.PublicKey {
        switch self {
        case let .secureEnclave(k): return k.publicKey
        case let .software(k): return k.publicKey
        }
    }

    public var publicKeyData: Data { publicKey.x963Representation }

    public func sharedSecret(with peer: P256.KeyAgreement.PublicKey) throws -> Data {
        switch self {
        case let .secureEnclave(k): return LinkCrypto.raw(try k.sharedSecretFromKeyAgreement(with: peer))
        case let .software(k): return LinkCrypto.raw(try k.sharedSecretFromKeyAgreement(with: peer))
        }
    }
}

/// Keeps the identity key and the paired PCs in one Keychain item, so an update of this
/// unsigned app asks for Keychain access at most once ("Always Allow").
public final class LinkKeyStore {
    public static let shared = LinkKeyStore()

    private let service = "com.petrbytes.halcyon.link"
    private let account = "identity"
    private struct Stored: Codable {
        var secureEnclave: Bool
        var key: Data
        var pcs: [PairedPC]
    }
    private var cache: Stored?
    private let lock = NSLock()

    /// Loads (or creates) the identity. Touches the Keychain only on first use.
    public func identity() throws -> LinkIdentity {
        lock.lock(); defer { lock.unlock() }
        let stored = try loadOrCreate()
        if stored.secureEnclave {
            return .secureEnclave(try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: stored.key))
        }
        return .software(try P256.KeyAgreement.PrivateKey(rawRepresentation: stored.key))
    }

    public func pairedPCs() -> [PairedPC] {
        lock.lock(); defer { lock.unlock() }
        return (try? loadOrCreate().pcs) ?? []
    }

    public func savePC(_ pc: PairedPC) throws {
        lock.lock(); defer { lock.unlock() }
        var stored = try loadOrCreate()
        stored.pcs.removeAll { $0.publicKey == pc.publicKey }
        stored.pcs.append(pc)
        try write(stored)
    }

    /// Revokes a PC: it can no longer connect to this Mac without pairing again.
    public func forgetPC(_ fingerprint: String) throws {
        lock.lock(); defer { lock.unlock() }
        var stored = try loadOrCreate()
        stored.pcs.removeAll { $0.fingerprint == fingerprint }
        try write(stored)
    }

    // MARK: Keychain

    private func loadOrCreate() throws -> Stored {
        if let cache { return cache }
        if let data = try read(), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            cache = stored
            return stored
        }
        let stored = Self.makeIdentity()
        try write(stored)
        return stored
    }

    private static func makeIdentity() -> Stored {
        // The Secure Enclave keeps the key unextractable. Some unsigned builds aren't allowed
        // to use it, so the key must also survive a test agreement before it's kept.
        if SecureEnclave.isAvailable, let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(),
           (try? key.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PrivateKey().publicKey)) != nil,
           (try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: key.dataRepresentation)) != nil {
            return Stored(secureEnclave: true, key: key.dataRepresentation, pcs: [])
        }
        return Stored(secureEnclave: false, key: P256.KeyAgreement.PrivateKey().rawRepresentation, pcs: [])
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    private func read() throws -> Data? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw LinkError.keychain(status) }
        return result as? Data
    }

    private func write(_ stored: Stored) throws {
        let data = try JSONEncoder().encode(stored)
        let status = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Halcyon PC Link"
            add[kSecAttrDescription as String] = "Halcyon's key for talking to your paired PCs"
            let added = SecItemAdd(add as CFDictionary, nil)
            guard added == errSecSuccess else { throw LinkError.keychain(added) }
        } else if status != errSecSuccess {
            throw LinkError.keychain(status)
        }
        cache = stored
    }
}
