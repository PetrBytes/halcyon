import CryptoKit
import XCTest
@testable import HalcyonLink

/// Known-answer vectors from docs/PC_LINK.md, generated independently by
/// windows/tools/link_reference.py (Python `cryptography`). The Windows app's tests pin the
/// same values, so the two implementations can't drift apart unnoticed.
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
    static let pair_transcript = "cc9ded4df461183bb7712ce8ed9122c024a35a7e4d1c34cad7f8b6352a4887d0"
    static let pair_check = "901965"
    static let pair_secret = "357716"
    static let pair_confirm_pc = "720f75bd116f5060daeb46f98c43e17b30c31b86dcee9a2aaf4174f72072c01f"
    static let pair_confirm_mac = "8a45d10fc25f3af436cefcb983c576a24aabf5f52bdf5b15c0f93ac5ea5b0940"
    static let pc_fingerprint = "9eb747f6"
    static let mac_fingerprint = "c2159f05"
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
        XCTAssertEqual(f0.startIndex, 0, "sealed frames must be ordinary zero-based Data")
        var tampered = f0
        tampered[tampered.startIndex + 3] ^= 0x01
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

    func testPairingMatchesVectors() throws {
        let macKey = Data(hex: Vector.mac_static_pub), pcKey = Data(hex: Vector.pc_static_pub)
        let na = Data(hex: Vector.pair_mac_nonce), nb = Data(hex: Vector.pair_pc_nonce)
        XCTAssertEqual(LinkCrypto.commitment(nonce: nb, pcKey: pcKey, macKey: macKey).hex, Vector.pair_commitment)
        let t = LinkCrypto.pairingTranscript(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: nb)
        XCTAssertEqual(t.hex, Vector.pair_transcript)
        XCTAssertEqual(LinkCrypto.pairingCheck(t), Vector.pair_check)
        XCTAssertEqual(LinkCrypto.pairingConfirm(transcript: t, side: .pc, secret: Vector.pair_secret).hex, Vector.pair_confirm_pc)
        XCTAssertEqual(LinkCrypto.pairingConfirm(transcript: t, side: .mac, secret: Vector.pair_secret).hex, Vector.pair_confirm_mac)
        XCTAssertEqual(LinkCrypto.fingerprint(pcKey), Vector.pc_fingerprint)
        XCTAssertEqual(LinkCrypto.fingerprint(macKey), Vector.mac_fingerprint)
    }

    func testPairingProofsDependOnEverything() throws {
        let macKey = Data(hex: Vector.mac_static_pub), pcKey = Data(hex: Vector.pc_static_pub)
        let na = Data(hex: Vector.pair_mac_nonce), nb = Data(hex: Vector.pair_pc_nonce)
        let t = LinkCrypto.pairingTranscript(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: nb)
        // Someone in the middle swaps a key or a nonce: the transcript, and so the proofs, change.
        let other = LinkCrypto.pairingTranscript(macKey: macKey, pcKey: Data(hex: Vector.pc_ephemeral_pub), macNonce: na, pcNonce: nb)
        XCTAssertNotEqual(other, t)
        XCTAssertNotEqual(LinkCrypto.pairingTranscript(macKey: macKey, pcKey: pcKey, macNonce: na, pcNonce: na), t)
        XCTAssertNotEqual(LinkCrypto.pairingConfirm(transcript: other, side: .pc, secret: Vector.pair_secret).hex, Vector.pair_confirm_pc)
        // A wrong secret doesn't verify, and one side's proof can't be replayed as the other's.
        XCTAssertNotEqual(LinkCrypto.pairingConfirm(transcript: t, side: .pc, secret: "357717").hex, Vector.pair_confirm_pc)
        XCTAssertNotEqual(Vector.pair_confirm_pc, Vector.pair_confirm_mac)

        XCTAssertEqual(LinkCrypto.pairingCheck(t).count, 6)
        for _ in 0..<200 {
            let secret = LinkCrypto.pairingSecret()
            XCTAssertEqual(secret.count, 6)
            XCTAssertTrue(secret.allSatisfy { $0.isASCII && $0.isNumber })
        }
        XCTAssertTrue(LinkCrypto.equal(Data([1, 2]), Data([1, 2])))
        XCTAssertFalse(LinkCrypto.equal(Data([1, 2]), Data([1, 3])))
        XCTAssertFalse(LinkCrypto.equal(Data([1, 2]), Data([1, 2, 3])))
    }

    func testPeerNamesAreMadeSafeToShow() {
        XCTAssertEqual(LinkSession.cleanName("DESKTOP-ABC", fallback: "PC"), "DESKTOP-ABC")
        XCTAssertEqual(LinkSession.cleanName("  Gaming\nPC\u{7}\t ", fallback: "PC"), "GamingPC")
        XCTAssertEqual(LinkSession.cleanName("\n\r", fallback: "PC"), "PC")
        XCTAssertEqual(LinkSession.cleanName(String(repeating: "x", count: 500), fallback: "PC").count, 64)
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
        XCTAssertThrowsError(try Wire.decode(PCGame.self, Data(#"{"t":"game","state":7}"#.utf8)))
        XCTAssertThrowsError(try Wire.base64("AAAA", expect: 65), "wrong key length")
        XCTAssertThrowsError(try Wire.base64("%%%"))
    }

    func testPairingMessagesMatchTheSpec() throws {
        let confirm = try JSONSerialization.jsonObject(with: Wire.encode(PairConfirm(m: "AAAA"))) as? [String: Any]
        XCTAssertEqual(confirm?["t"] as? String, "pair-confirm")
        XCTAssertEqual(confirm?["m"] as? String, "AAAA")
        XCTAssertEqual(try Wire.decode(PairConfirm.self, Data(#"{"t":"pair-confirm","m":"QUJD","extra":1}"#.utf8)).m, "QUJD")
        XCTAssertThrowsError(try Wire.decode(PairConfirm.self, Data(#"{"t":"pair-confirm"}"#.utf8)), "a confirm without its proof is malformed")

        // The session hello carries the two keys and the version, and nothing else.
        let hello = try JSONSerialization.jsonObject(with: Wire.encode(Hello(id: "a", e: "b"))) as? [String: Any]
        XCTAssertEqual(Set((hello ?? [:]).keys), Set(["t", "v", "id", "e"]))
        XCTAssertEqual(hello?["v"] as? Int, 1)

        let cancel = try Wire.decode(Bare.self, Data(#"{"t":"pair-cancel","code":"wrong-code"}"#.utf8))
        XCTAssertEqual(cancel.code, "wrong-code")
    }

    func testGameAndSensorsDecode() throws {
        let json = #"{"t":"game","state":"playing","name":"Minecraft","exe":"javaw.exe","pid":4,"api":"Other","fps":143.9,"avg":141,"low1":96.5,"low01":71,"ft":6.95,"ftMax":21.4,"stutters":2,"frames":51000,"since":1796670000,"last":{"name":"Valorant","until":1796660000,"avg":240,"low1":180}}"#
        let g = try Wire.decode(PCGame.self, Data(json.utf8))
        XCTAssertTrue(g.isPlaying)
        XCTAssertEqual(g.name, "Minecraft")
        XCTAssertEqual(g.low1, 96.5)
        XCTAssertEqual(g.last?.name, "Valorant")
        let denied = try Wire.decode(PCGame.self, Data(#"{"t":"game","state":"denied"}"#.utf8))
        XCTAssertFalse(denied.isPlaying)

        let stats = #"{"t":"stats","temps":[{"n":"CPU Package","k":"c","v":61.5}],"fans":[{"n":"CPU fan","k":"o","v":1240}],"disks":[{"i":0,"letters":"C:","r":100,"w":5,"a":0.25,"temp":38}],"nets":[{"name":"Wi-Fi","kind":"w","rx":1000,"tx":20,"speed":866000000,"ip":"192.168.1.20"}],"processes":250,"commit":1,"commitLimit":2}"#
        let s = try Wire.decode(PCStats.self, Data(stats.utf8))
        XCTAssertEqual(s.temps?.first?.kind, .cpu)
        XCTAssertEqual(s.fans?.first?.v, 1240)
        XCTAssertEqual(s.disks?.first?.a, 0.25)
        XCTAssertEqual(s.nets?.first?.ip, "192.168.1.20")
        XCTAssertEqual(s.processes, 250)
    }
}
