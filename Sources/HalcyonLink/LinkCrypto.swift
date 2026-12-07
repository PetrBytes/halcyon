import CryptoKit
import Foundation

// Security model for the link between Halcyon (Mac) and Halcyon Link (Windows PC).
//
//  - Each side has a long-term P-256 identity key. The Mac's private key never leaves the
//    Keychain (or the Secure Enclave where the Mac allows it).
//  - Pairing is a commit-then-reveal exchange (as Bluetooth does) that gives both sides the
//    same 6 digits only if nobody is in the middle, plus 6 secret digits the Mac makes up.
//    The Mac shows all 12; the person types them into the PC. The PC checks the first half
//    itself and proves it knows the second half, and the Mac proves the same back, so there
//    is no "Allow" button to click by mistake and nothing to brute-force offline. The PC only
//    pairs while its pairing window is open. docs/PC_LINK.md has the whole protocol.
//  - Every session does a fresh ephemeral ECDH mixed with both identity keys (ee, es, se),
//    so it is authenticated both ways and past traffic stays safe if a key leaks later.
//  - After the handshake every frame is AES-256-GCM with a per-direction key and a counter
//    nonce, so frames can't be read, changed, replayed, dropped or reordered unnoticed.
//  - Frames are length-prefixed with hard size caps, checked before any allocation.

public enum LinkCrypto {
    public static let protocolVersion = 1
    static let pairLabel = Data("halcyon-pair".utf8)
    static let pairPCLabel = Data("halcyon-pair-pc".utf8)
    static let pairMacLabel = Data("halcyon-pair-mac".utf8)
    static let sessionLabel = Data("halcyon-link-v1".utf8)
    static let keysInfo = Data("halcyon-link-v1 keys".utf8)

    /// Fresh random bytes (nonces).
    public static func random(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &g) })
    }

    /// Short, human-checkable ID of a public key: first 8 hex digits of its SHA-256.
    public static func fingerprint(_ publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// The PC's commitment to its pairing nonce: HMAC-SHA256(key: Nb, PKpc ‖ PKmac).
    public static func commitment(nonce: Data, pcKey: Data, macKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: pcKey + macKey, using: SymmetricKey(data: nonce)))
    }

    /// What pairing binds together: SHA-256("halcyon-pair" ‖ PKmac ‖ PKpc ‖ Na ‖ Nb).
    public static func pairingTranscript(macKey: Data, pcKey: Data, macNonce: Data, pcNonce: Data) -> Data {
        Data(SHA256.hash(data: pairLabel + macKey + pcKey + macNonce + pcNonce))
    }

    /// The public half of the pairing code: 6 digits both sides work out from the transcript.
    /// They only agree when both sides saw the same keys and nonces.
    public static func pairingCheck(_ transcript: Data) -> String {
        let d = Array(transcript.prefix(4))
        guard d.count == 4 else { return "000000" }
        let value = UInt32(d[0]) << 24 | UInt32(d[1]) << 16 | UInt32(d[2]) << 8 | UInt32(d[3])
        return String(format: "%06u", value % 1_000_000)
    }

    /// The secret half: 6 random digits that only travel by eye and keyboard.
    public static func pairingSecret() -> String {
        var g = SystemRandomNumberGenerator()
        return String(format: "%06u", UInt32.random(in: 0..<1_000_000, using: &g))
    }

    public enum PairingSide: Sendable { case pc, mac }

    /// Proof that a side knows the secret half: HMAC-SHA256(key: transcript, label ‖ secret).
    public static func pairingConfirm(transcript: Data, side: PairingSide, secret: String) -> Data {
        let label = side == .pc ? pairPCLabel : pairMacLabel
        return Data(HMAC<SHA256>.authenticationCode(for: label + Data(secret.utf8), using: SymmetricKey(data: transcript)))
    }

    /// Session keys from the three ECDH results (ee, es, se) and the transcript.
    /// Returns (Mac → PC key, PC → Mac key).
    public static func sessionKeys(ee: Data, es: Data, se: Data,
                                   macStatic: Data, macEphemeral: Data,
                                   pcStatic: Data, pcEphemeral: Data) -> (macToPC: SymmetricKey, pcToMac: SymmetricKey) {
        let transcript = Data(SHA256.hash(data: sessionLabel + macStatic + macEphemeral + pcStatic + pcEphemeral))
        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ee + es + se),
                                         salt: transcript, info: keysInfo, outputByteCount: 64)
        let bytes = okm.withUnsafeBytes { Data($0) }
        return (SymmetricKey(data: bytes.prefix(32)), SymmetricKey(data: bytes.suffix(32)))
    }

    /// Raw ECDH output (the shared point's X coordinate, big-endian).
    public static func raw(_ secret: SharedSecret) -> Data {
        secret.withUnsafeBytes { Data($0) }
    }

    /// Constant-time comparison for MACs and commitments.
    public static func equal(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }
}

public enum LinkError: Error, Equatable, CustomStringConvertible {
    case frameTooLarge(Int)
    case badFrame
    case decryptFailed
    case closed
    case timeout
    case protocolError(String)
    case rejected(String)
    case identityMismatch
    case keychain(OSStatus)

    public var description: String {
        switch self {
        case let .frameTooLarge(n): return "The PC sent an oversized message (\(n) bytes)."
        case .badFrame: return "The PC sent a malformed message."
        case .decryptFailed: return "A message failed its integrity check."
        case .closed: return "The connection closed."
        case .timeout: return "The PC didn't answer in time."
        case let .protocolError(s): return s
        case let .rejected(s): return s
        case .identityMismatch: return "This PC's identity key changed. Forget it and pair again if you reinstalled Halcyon Link."
        case let .keychain(status): return "Keychain error \(status)."
        }
    }
}

/// AES-256-GCM with a separate key and counter per direction. The 12-byte nonce is four zero
/// bytes and the frame counter (big-endian), so it is never sent and never reused.
public struct FrameCipher {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private(set) var sendCounter: UInt64 = 0
    private(set) var receiveCounter: UInt64 = 0
    static let tagSize = 16

    public init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    static func nonce(_ counter: UInt64) -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try! AES.GCM.Nonce(data: bytes)   // always 12 bytes
    }

    /// ciphertext ‖ tag
    public mutating func seal(_ plaintext: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: sendKey, nonce: Self.nonce(sendCounter))
        sendCounter += 1
        // A fresh buffer: `box.ciphertext` is a slice whose indices don't start at zero.
        var frame = Data(capacity: plaintext.count + Self.tagSize)
        frame.append(box.ciphertext)
        frame.append(box.tag)
        return frame
    }

    public mutating func open(_ frame: Data) throws -> Data {
        guard frame.count >= Self.tagSize else { throw LinkError.decryptFailed }
        do {
            let box = try AES.GCM.SealedBox(nonce: Self.nonce(receiveCounter),
                                            ciphertext: frame.dropLast(Self.tagSize),
                                            tag: frame.suffix(Self.tagSize))
            let plain = try AES.GCM.open(box, using: receiveKey)
            receiveCounter += 1
            return plain
        } catch {
            throw LinkError.decryptFailed
        }
    }
}

/// Splits a byte stream into frames: 4-byte big-endian length, then that many bytes.
/// Rejects a frame the moment its header says it is too big, before buffering it.
public struct FrameDecoder {
    public var maxFrame: Int
    private var buffer = Data()

    public init(maxFrame: Int) { self.maxFrame = maxFrame }

    public mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var frames: [Data] = []
        while buffer.count >= 4 {
            let b = Array(buffer.prefix(4))
            let length = Int(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
            guard length > 0 else { throw LinkError.badFrame }
            guard length <= maxFrame else { throw LinkError.frameTooLarge(length) }
            guard buffer.count >= 4 + length else { break }
            frames.append(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return frames
    }

    public static func encode(_ payload: Data) -> Data {
        var out = Data(capacity: payload.count + 4)
        withUnsafeBytes(of: UInt32(payload.count).bigEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }
}

public enum LinkConstants {
    /// Port Halcyon Link listens on when it isn't found through Bonjour.
    public static let defaultPort: UInt16 = 47_110
}
