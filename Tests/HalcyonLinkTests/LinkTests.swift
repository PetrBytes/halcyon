import CryptoKit
import XCTest
@testable import HalcyonLink

/// Known-answer vectors, generated independently with Python's `cryptography` package
/// (docs/PC_LINK_VECTORS.md has the same values for the Windows side).
private enum Vector {
    static let mac_static_priv = "b24ce8dc08d469385b0dcd19793eda537f1e736f26826162ede66c3144440e2c"
    static let mac_ephemeral_priv = "d72b91157c47ee8a30186c05ac1c6e085b22e7de37f6c305ce19ccdafb4ef899"
    static let pc_static_priv = "7b451b074832b76b20a869d485ab372119ff49cefa81dc965c4b0dad77dc879f"
    static let pc_ephemeral_priv = "eba56b639d55dbe53539751bbfe4b4acede93ef863cd57c6f466f4ffeb6aafe3"
    static let mac_static_pub = "0484b4d31ece7077e07e4395898d90473a6784d4a237134dd386f1a88a1a0b5a9a61a2e86d9d493906a1e53d47d7e426f44fb406deb779ca2103a1f9bb68bd35d1"
    static let mac_ephemeral_pub = "043ae07941d40369e74b76517ec76d46817713f7a5e3f76bf063b2ab3cfce9260299e793d419234956c65d9adf59b35c02f90ba21cd1b11af47d965f0f65130b25"
    static let pc_static_pub = "042eb2256ad4f9d6e90c734346953efd30ac3488367a8a3a0581a0000194399aba1519def2994bbb2f31b8be4422753c1f8c1dbb01a98c201ae1b4e395a431bc5a"
    static let pc_ephemeral_pub = "04baaa4e1148fc39456e51b7289f1efef796bbab55eb1da197024d641045076f6e62c90a6553947957bdc896500263074f371b7cf626e8ba0a64f0c225d9439bc1"
    static let ee = "70e32facf7d2e07c49c2a3ffe2168fd66b9117ee7830493838bb59390db53b28"
    static let es = "d20f995de5a59ad88f29b0c3f1fb3184009d4fbf85611edc962e2fb345f1fcb8"
    static let se = "b2ffccc9c313b4ba175a6f5b022934ef4cde6f5772942dd4a48c4cb4210d3cc1"
    static let transcript = "9413b22880db61c0e9076a37b7b376d1dbfb90a496442f9abe314cb6141e4ae9"
    static let key_mac_to_pc = "6e0ff8ffa694ad2d86c83ba3bc9a7397db191f028094befb19c113c5405da3ce"
    static let key_pc_to_mac = "947a920044e76e86a21d8f999c9a122792509fb44ef7d0b5d996841a69a29bb1"
    static let plaintext_mac_to_pc = #"{"t":"sub","stats":true}"#
    static let sealed_mac_to_pc_counter0 = "5de8616baea687513ee704c3e4d33ea34f9f8c71bbdf9f0b038d6de5b9be7b61fdf24f758eef2a02"
    static let sealed_mac_to_pc_counter1 = "ad993a0156da16348847fd38fbb673d5a82b39ec67a319d71bf9a9d991f4b77454a88ec3c18d7483"
    static let plaintext_pc_to_mac = #"{"t":"info","host":"PC"}"#
    static let sealed_pc_to_mac_counter0 = "c69c2eaf86c00b75dd842633293df3b2bd682774143a7451d6b8e82ef08b5533c7b5c1f114eb4aad"
    static let pair_mac_nonce = "000102030405060708090a0b0c0d0e0f"
    static let pair_pc_nonce = "101112131415161718191a1b1c1d1e1f"
    static let pair_commitment = "1758ef7b2c23e65e3ecbed32d01e4fecf5285409ca318d2dca671c0da2afadf1"
    static let pair_code = "901965"
    static let pc_fingerprint = "9eb747f6"
}

private extension Data {
    init(hex: String) {
        var bytes = [UInt8]()
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            bytes.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        self.init(bytes)
    }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

final class LinkCryptoTests: XCTestCase {
    private func key(_ hex: String) throws -> P256.KeyAgreement.PrivateKey {
        try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(hex: hex))
    }

    func testPublicKeysAndECDHMatchVectors() throws {
        let ms = try key(Vector.mac_static_priv), me = try key(Vector.mac_ephemeral_priv)
        let ps = try key(Vector.pc_static_priv), pe = try key(Vector.pc_ephemeral_priv)
        XCTAssertEqual(ms.publicKey.x963Representation.hex, Vector.mac_static_pub)
        XCTAssertEqual(pe.publicKey.x963Representation.hex, Vector.pc_ephemeral_pub)
        let ee = LinkCrypto.raw(try me.sharedSecretFromKeyAgreement(with: pe.publicKey))
        let es = LinkCrypto.raw(try me.sharedSecretFromKeyAgreement(with: ps.publicKey))
        let se = LinkCrypto.raw(try ms.sharedSecretFromKeyAgreement(with: pe.publicKey))
        XCTAssertEqual(ee.hex, Vector.ee)
        XCTAssertEqual(es.hex, Vector.es)
        XCTAssertEqual(se.hex, Vector.se)
    }

    func testSessionKeysMatchVectorsAndBothSidesAgree() throws {
        let ms = try key(Vector.mac_static_priv), me = try key(Vector.mac_ephemeral_priv)
        let ps = try key(Vector.pc_static_priv), pe = try key(Vector.pc_ephemeral_priv)
        func derive(ee: Data, es: Data, se: Data) -> (SymmetricKey, SymmetricKey) {
            LinkCrypto.sessionKeys(ee: ee, es: es, se: se,
                                   macStatic: ms.publicKey.x963Representation, macEphemeral: me.publicKey.x963Representation,
                                   pcStatic: ps.publicKey.x963Representation, pcEphemeral: pe.publicKey.x963Representation)
        }
        let mac = derive(ee: LinkCrypto.raw(try me.sharedSecretFromKeyAgreement(with: pe.publicKey)),
                         es: LinkCrypto.raw(try me.sharedSecretFromKeyAgreement(with: ps.publicKey)),
                         se: LinkCrypto.raw(try ms.sharedSecretFromKeyAgreement(with: pe.publicKey)))
        // The PC computes the same three secrets from its side.
        let pc = derive(ee: LinkCrypto.raw(try pe.sharedSecretFromKeyAgreement(with: me.publicKey)),
                        es: LinkCrypto.raw(try ps.sharedSecretFromKeyAgreement(with: me.publicKey)),
                        se: LinkCrypto.raw(try pe.sharedSecretFromKeyAgreement(with: ms.publicKey)))
        let macToPC = mac.0.withUnsafeBytes { Data($0) }, pcToMac = mac.1.withUnsafeBytes { Data($0) }
        XCTAssertEqual(macToPC.hex, Vector.key_mac_to_pc)
        XCTAssertEqual(pcToMac.hex, Vector.key_pc_to_mac)
        XCTAssertEqual(pc.0.withUnsafeBytes { Data($0) }, macToPC)
        XCTAssertEqual(pc.1.withUnsafeBytes { Data($0) }, pcToMac)
    }

    func testFrameCipherMatchesVectorsAndRejectsTamperReplayAndReorder() throws {
        let k1 = SymmetricKey(data: Data(hex: Vector.key_mac_to_pc))
        let k2 = SymmetricKey(data: Data(hex: Vector.key_pc_to_mac))
        var mac = FrameCipher(sendKey: k1, receiveKey: k2)
        var pc = FrameCipher(sendKey: k2, receiveKey: k1)
        let plain = Data(Vector.plaintext_mac_to_pc.utf8)
        let f0 = try mac.seal(plain)
        let f1 = try mac.seal(plain)
        XCTAssertEqual(f0.hex, Vector.sealed_mac_to_pc_counter0)
        XCTAssertEqual(f1.hex, Vector.sealed_mac_to_pc_counter1)
        XCTAssertNotEqual(f0, f1, "same plaintext must never repeat on the wire")

        // Reordered: frame 1 can't be opened as frame 0.
        var reorder = pc
        XCTAssertThrowsError(try reorder.open(f1))
        // Tampered: one flipped bit fails.
        var tampered = f0
        tampered[3] ^= 0x01
        var t = pc
        XCTAssertThrowsError(try t.open(tampered))
        // In order works, and a replay of frame 0 then fails.
        XCTAssertEqual(try pc.open(f0), plain)
        XCTAssertThrowsError(try pc.open(f0))
        XCTAssertEqual(try pc.open(f1), plain)

        let reply = try pc.seal(Data(Vector.plaintext_pc_to_mac.utf8))
        XCTAssertEqual(reply.hex, Vector.sealed_pc_to_mac_counter0)
        XCTAssertEqual(try mac.open(reply), Data(Vector.plaintext_pc_to_mac.utf8))
        XCTAssertThrowsError(try mac.open(Data([1, 2, 3])), "shorter than a tag")
    }

    func testPairingCodeCommitmentAndFingerprint() throws {
        let macKey = Data(hex: Vector.mac_static_pub), pcKey = Data(hex: Vector.pc_static_pub)
        let na = Data(hex: Vector.pair_mac_nonce), nb = Data(hex: Vector.pair_pc_nonce)
        XCTAssertEqual(LinkCrypto.commitment(nonce: nb, pcKey: pcKey, macKey: macKey).hex, Vector.pair_commitment)
        XCTAssertEqual(LinkCrypto.pairingCode(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: nb), Vector.pair_code)
        XCTAssertEqual(LinkCrypto.fingerprint(pcKey), Vector.pc_fingerprint)
        // A different nonce gives a different code (with overwhelming probability).
        XCTAssertNotEqual(LinkCrypto.pairingCode(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: na), Vector.pair_code)
        XCTAssertEqual(LinkCrypto.pairingCode(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: nb).count, 6)
        XCTAssertTrue(LinkCrypto.equal(Data([1, 2]), Data([1, 2])))
        XCTAssertFalse(LinkCrypto.equal(Data([1, 2]), Data([1, 3])))
        XCTAssertFalse(LinkCrypto.equal(Data([1, 2]), Data([1, 2, 3])))
    }
}

final class FrameDecoderTests: XCTestCase {
    func testSplitsFramesAcrossChunks() throws {
        var d = FrameDecoder(maxFrame: 1024)
        let stream = FrameDecoder.encode(Data("hello".utf8)) + FrameDecoder.encode(Data("world!".utf8))
        var frames: [Data] = []
        for byte in stream { frames += try d.append(Data([byte])) }
        XCTAssertEqual(frames, [Data("hello".utf8), Data("world!".utf8)])
    }

    func testManyFramesInOneChunk() throws {
        var d = FrameDecoder(maxFrame: 1024)
        let payloads = (0..<50).map { Data("frame \($0)".utf8) }
        let frames = try d.append(payloads.reduce(Data()) { $0 + FrameDecoder.encode($1) })
        XCTAssertEqual(frames, payloads)
    }

    func testRejectsOversizedFrameFromItsHeaderAlone() {
        var d = FrameDecoder(maxFrame: 8 * 1024)
        // Header claims 4 GB; only the 4 header bytes ever arrive.
        XCTAssertThrowsError(try d.append(Data([0xFF, 0xFF, 0xFF, 0xFF]))) { error in
            XCTAssertEqual(error as? LinkError, .frameTooLarge(Int(UInt32.max)))
        }
        var d2 = FrameDecoder(maxFrame: 16)
        XCTAssertThrowsError(try d2.append(FrameDecoder.encode(Data(count: 17))))
        var d3 = FrameDecoder(maxFrame: 16)
        XCTAssertEqual(try d3.append(FrameDecoder.encode(Data(count: 16))).count, 1)
    }

    func testRejectsEmptyFrame() {
        var d = FrameDecoder(maxFrame: 16)
        XCTAssertThrowsError(try d.append(Data([0, 0, 0, 0]))) { XCTAssertEqual($0 as? LinkError, .badFrame) }
    }

    func testWaitsForIncompleteFrames() throws {
        var d = FrameDecoder(maxFrame: 64)
        XCTAssertEqual(try d.append(Data([0, 0, 0, 5, 1, 2])), [])
        XCTAssertEqual(try d.append(Data([3, 4, 5])), [Data([1, 2, 3, 4, 5])])
    }
}

final class WireTests: XCTestCase {
    func testStatsDecodeIgnoresUnknownFieldsAndMissingOnes() throws {
        let json = #"{"t":"stats","cpu":0.25,"cores":[0.1,0.9],"gpuTemp":61.5,"somethingNew":{"x":1}}"#
        let s = try Wire.decode(PCStats.self, Data(json.utf8))
        XCTAssertEqual(s.cpu, 0.25)
        XCTAssertEqual(s.cores, [0.1, 0.9])
        XCTAssertEqual(s.gpuTemp, 61.5)
        XCTAssertNil(s.ramUsed)
        XCTAssertEqual(try Wire.type(of: Data(json.utf8)), "stats")
    }

    func testMalformedFramesAreRejected() {
        XCTAssertThrowsError(try Wire.type(of: Data("not json".utf8)))
        XCTAssertThrowsError(try Wire.type(of: Data(#"{"no":"type"}"#.utf8)))
        XCTAssertThrowsError(try Wire.decode(PCAudio.self, Data(#"{"t":"audio","devices":"oops"}"#.utf8)))
        XCTAssertThrowsError(try Wire.base64("AAAA", expect: 65), "wrong key length")
        XCTAssertThrowsError(try Wire.base64("%%%"))
    }

    func testAudioAndCommandsRoundTrip() throws {
        let json = #"{"t":"audio","devices":[{"id":"d1","name":"Speakers","volume":0.5,"muted":false,"default":true}],"sessions":[{"id":"s1","dev":"d1","name":"Spotify","volume":0.8,"muted":true}],"sonar":{"mode":"classic","channels":[{"id":"game","volume":1,"muted":false}],"chatMix":-0.2}}"#
        let a = try Wire.decode(PCAudio.self, Data(json.utf8))
        XCTAssertEqual(a.devices.first?.isDefault, true)
        XCTAssertEqual(a.sessions.first?.muted, true)
        XCTAssertEqual(a.sonar?.channels.first?.title, "Game")
        XCTAssertEqual(a.sonar?.chatMix, -0.2)

        let cmd = SetCommand(target: "device", id: "d1", makeDefault: true)
        let obj = try JSONSerialization.jsonObject(with: Wire.encode(cmd)) as? [String: Any]
        XCTAssertEqual(obj?["t"] as? String, "set")
        XCTAssertEqual(obj?["default"] as? Bool, true)
        XCTAssertNil(obj?["volume"])
    }
}
