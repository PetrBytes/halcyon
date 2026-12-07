#!/usr/bin/env python3
"""Reference implementation of the Halcyon Link crypto (docs/PC_LINK.md), used to
generate and check the test vectors that both the C++ and the Swift tests pin.

Needs the `cryptography` package. Run:  py -3.13 link_reference.py
"""
import hashlib
import hmac
import json
import struct

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

PAIR_LABEL = b"halcyon-pair"
PAIR_PC_LABEL = b"halcyon-pair-pc"
PAIR_MAC_LABEL = b"halcyon-pair-mac"
SESSION_LABEL = b"halcyon-link-v1"
KEYS_INFO = b"halcyon-link-v1 keys"


def private_key(hex_scalar: str) -> ec.EllipticCurvePrivateKey:
    return ec.derive_private_key(int(hex_scalar, 16), ec.SECP256R1())


def public_bytes(key: ec.EllipticCurvePrivateKey) -> bytes:
    """65-byte uncompressed X9.63 point: 04 || X || Y."""
    return key.public_key().public_bytes(serialization.Encoding.X962,
                                         serialization.PublicFormat.UncompressedPoint)


def ecdh(private: ec.EllipticCurvePrivateKey, peer_public: bytes) -> bytes:
    """Shared point's X coordinate, 32 bytes big-endian."""
    peer = ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), peer_public)
    return private.exchange(ec.ECDH(), peer)


def fingerprint(public: bytes) -> str:
    return hashlib.sha256(public).digest()[:4].hex()


def commitment(pc_nonce: bytes, pc_key: bytes, mac_key: bytes) -> bytes:
    return hmac.new(pc_nonce, pc_key + mac_key, hashlib.sha256).digest()


def pair_transcript(mac_key: bytes, pc_key: bytes, mac_nonce: bytes, pc_nonce: bytes) -> bytes:
    return hashlib.sha256(PAIR_LABEL + mac_key + pc_key + mac_nonce + pc_nonce).digest()


def check_code(transcript: bytes) -> str:
    """The public half of the pairing code: 6 digits."""
    return "%06d" % (struct.unpack(">I", transcript[:4])[0] % 1_000_000)


def pair_confirm(transcript: bytes, label: bytes, secret_digits: str) -> bytes:
    return hmac.new(transcript, label + secret_digits.encode("ascii"), hashlib.sha256).digest()


def session_keys(ee: bytes, es: bytes, se: bytes, mac_static: bytes, mac_eph: bytes,
                 pc_static: bytes, pc_eph: bytes):
    transcript = hashlib.sha256(SESSION_LABEL + mac_static + mac_eph + pc_static + pc_eph).digest()
    okm = HKDF(algorithm=hashes.SHA256(), length=64, salt=transcript, info=KEYS_INFO).derive(ee + es + se)
    return transcript, okm[:32], okm[32:]


def seal(key: bytes, counter: int, plaintext: bytes) -> bytes:
    """ciphertext || 16-byte tag; nonce = 4 zero bytes || 8-byte big-endian counter."""
    return AESGCM(key).encrypt(b"\x00" * 4 + struct.pack(">Q", counter), plaintext, None)


def open_(key: bytes, counter: int, sealed: bytes) -> bytes:
    return AESGCM(key).decrypt(b"\x00" * 4 + struct.pack(">Q", counter), sealed, None)


def vectors() -> dict:
    v = {
        "mac_static_priv": "b24ce8dc08d469385b0dcd19793eda537f1e736f26826162ede66c3144440e2c",
        "mac_ephemeral_priv": "d72b91157c47ee8a30186c05ac1c6e085b22e7de37f6c305ce19ccdafb4ef899",
        "pc_static_priv": "7b451b074832b76b20a869d485ab372119ff49cefa81dc965c4b0dad77dc879f",
        "pc_ephemeral_priv": "eba56b639d55dbe53539751bbfe4b4acede93ef863cd57c6f466f4ffeb6aafe3",
    }
    ms, me = private_key(v["mac_static_priv"]), private_key(v["mac_ephemeral_priv"])
    ps, pe = private_key(v["pc_static_priv"]), private_key(v["pc_ephemeral_priv"])
    MS, ME, PS, PE = public_bytes(ms), public_bytes(me), public_bytes(ps), public_bytes(pe)
    v["mac_static_pub"], v["mac_ephemeral_pub"] = MS.hex(), ME.hex()
    v["pc_static_pub"], v["pc_ephemeral_pub"] = PS.hex(), PE.hex()

    ee, es, se = ecdh(me, PE), ecdh(me, PS), ecdh(ms, PE)
    assert ee == ecdh(pe, ME) and es == ecdh(ps, ME) and se == ecdh(pe, MS)
    v["ee"], v["es"], v["se"] = ee.hex(), es.hex(), se.hex()
    transcript, k_m2p, k_p2m = session_keys(ee, es, se, MS, ME, PS, PE)
    v["transcript"], v["key_mac_to_pc"], v["key_pc_to_mac"] = transcript.hex(), k_m2p.hex(), k_p2m.hex()

    v["plaintext_mac_to_pc"] = '{"t":"sub","stats":true}'
    v["sealed_mac_to_pc_counter0"] = seal(k_m2p, 0, v["plaintext_mac_to_pc"].encode()).hex()
    v["sealed_mac_to_pc_counter1"] = seal(k_m2p, 1, v["plaintext_mac_to_pc"].encode()).hex()
    v["plaintext_pc_to_mac"] = '{"t":"info","host":"PC"}'
    v["sealed_pc_to_mac_counter0"] = seal(k_p2m, 0, v["plaintext_pc_to_mac"].encode()).hex()

    na, nb = bytes(range(0, 16)), bytes(range(16, 32))
    v["pair_mac_nonce"], v["pair_pc_nonce"] = na.hex(), nb.hex()
    v["pair_commitment"] = commitment(nb, PS, MS).hex()
    t = pair_transcript(MS, PS, na, nb)
    v["pair_transcript"] = t.hex()
    v["pair_check"] = check_code(t)
    v["pair_secret"] = "357716"
    v["pair_code"] = v["pair_check"] + v["pair_secret"]
    v["pair_confirm_pc"] = pair_confirm(t, PAIR_PC_LABEL, v["pair_secret"]).hex()
    v["pair_confirm_mac"] = pair_confirm(t, PAIR_MAC_LABEL, v["pair_secret"]).hex()
    v["pc_fingerprint"] = fingerprint(PS)
    v["mac_fingerprint"] = fingerprint(MS)
    return v


if __name__ == "__main__":
    print(json.dumps(vectors(), indent=2))
