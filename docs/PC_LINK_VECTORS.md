# PC link: what the Mac implements, and test vectors

The Mac side (`Sources/HalcyonLink`) implements protocol version 1 as below. If
`docs/PC_LINK.md` (written with the Windows app) differs, that document wins and the Mac
follows it.

## Transport and discovery

- TCP, default port 47110. Bonjour/DNS-SD service `_halcyonlink._tcp`, TXT `id` = PC key
  fingerprint (first 4 bytes of SHA-256 of its public key, lowercase hex), `v` = protocol version.
- Frames: 4-byte big-endian length, then the payload. Length 0 is invalid. Handshake frames are
  capped at 8 KiB and session frames at 1 MiB; the cap is checked on the header, before buffering.
- Every payload is one JSON object with its type in `"t"`. Unknown types and fields are ignored.

## Keys

- P-256 ECDH. Public keys are 65-byte uncompressed X9.63 (`04 || X || Y`), base64 on the wire.
- ECDH output is the shared point's X coordinate, 32 bytes big-endian. Windows CNG's
  `BCRYPT_KDF_RAW_SECRET` returns it little-endian, so reverse it.
- The Mac keeps its private key in the Keychain (in the Secure Enclave when available).

## Pairing (numeric comparison with commitment)

Only while the PC's "Pair a Mac" window is open; otherwise it answers
`{"t":"error","code":"not-pairing","message":"…"}`.

1. Mac → PC `{"t":"pair-hello","v":1,"id":PKmac,"name":"Peter's MacBook Pro"}`
2. PC → Mac `{"t":"pair-commit","id":PKpc,"name":"DESKTOP-…","c":HMAC-SHA256(key: Nb, PKpc || PKmac)}` (Nb: 16 random bytes)
3. Mac → PC `{"t":"pair-nonce","n":Na}` (16 random bytes)
4. PC → Mac `{"t":"pair-nonce","n":Nb}`. The Mac checks the commitment.
5. Both show code = first 4 bytes of SHA-256(`"halcyon-pair"` || PKmac || PKpc || Na || Nb),
   big-endian, mod 1,000,000, as 6 digits.
6. Each side sends `{"t":"pair-confirm"}` when its person confirms, or `{"t":"pair-cancel"}`.
   Both store the other's key only after both confirmations. The Mac then closes and reconnects.

## Session handshake

1. Mac → PC `{"t":"hello","v":1,"id":PKmac,"e":EKmac,"name":"…"}`
2. PC → Mac `{"t":"hello","v":1,"id":PKpc,"e":EKpc}`, or `{"t":"error","code":"unknown-device"}` if
   PKmac isn't paired. The Mac aborts if PKpc isn't the key it paired with.
3. ee = ECDH(ek_mac, EKpc), es = ECDH(ek_mac, PKpc), se = ECDH(sk_mac, EKpc). The PC computes the
   same values as ECDH(ek_pc, EKmac), ECDH(sk_pc, EKmac) and ECDH(ek_pc, PKmac).
4. transcript = SHA-256(`"halcyon-link-v1"` || PKmac || EKmac || PKpc || EKpc);
   okm = HKDF-SHA256(ikm: ee || es || se, salt: transcript, info: `"halcyon-link-v1 keys"`, 64 bytes);
   Mac→PC key = okm[0..<32], PC→Mac key = okm[32..<64].
5. Then every frame is AES-256-GCM: payload = ciphertext || 16-byte tag, nonce = 4 zero bytes ||
   8-byte big-endian counter, one counter per direction starting at 0, no associated data.
   The PC's first encrypted frame is `info` (key confirmation). A frame that fails to open ends
   the connection.

## Session messages

PC → Mac: `info`, `stats` (about 1/s), `procs` (about every 2 s), `audio` (on change), `levels`
(about 20/s while subscribed), `pong` (echoes `ts`). Mac → PC: `sub` (`stats`, `procs`, `audio`,
`levels` booleans; the PC samples only what is subscribed), `ping` (`ts`), and `set` with `target`
`session` | `device` | `sonar` | `chatmix` and `id`, `volume` (0…1), `muted`, `value` (ChatMix
-1…1) or `default: true`. Field names are in `Sources/HalcyonLink/LinkMessages.swift`.
The PC must never act on anything else: no process control, files, URLs or commands.

## Test vectors

Generated with Python `cryptography` and checked by `Tests/HalcyonLinkTests`. Private keys are raw
32-byte scalars; everything is hex.

| name | value |
| --- | --- |
| `mac_static_priv` | `b24ce8dc08d469385b0dcd19793eda537f1e736f26826162ede66c3144440e2c` |
| `mac_ephemeral_priv` | `d72b91157c47ee8a30186c05ac1c6e085b22e7de37f6c305ce19ccdafb4ef899` |
| `pc_static_priv` | `7b451b074832b76b20a869d485ab372119ff49cefa81dc965c4b0dad77dc879f` |
| `pc_ephemeral_priv` | `eba56b639d55dbe53539751bbfe4b4acede93ef863cd57c6f466f4ffeb6aafe3` |
| `mac_static_pub` | `0484b4d31ece7077e07e4395898d90473a6784d4a237134dd386f1a88a1a0b5a9a61a2e86d9d493906a1e53d47d7e426f44fb406deb779ca2103a1f9bb68bd35d1` |
| `mac_ephemeral_pub` | `043ae07941d40369e74b76517ec76d46817713f7a5e3f76bf063b2ab3cfce9260299e793d419234956c65d9adf59b35c02f90ba21cd1b11af47d965f0f65130b25` |
| `pc_static_pub` | `042eb2256ad4f9d6e90c734346953efd30ac3488367a8a3a0581a0000194399aba1519def2994bbb2f31b8be4422753c1f8c1dbb01a98c201ae1b4e395a431bc5a` |
| `pc_ephemeral_pub` | `04baaa4e1148fc39456e51b7289f1efef796bbab55eb1da197024d641045076f6e62c90a6553947957bdc896500263074f371b7cf626e8ba0a64f0c225d9439bc1` |
| `ee` | `70e32facf7d2e07c49c2a3ffe2168fd66b9117ee7830493838bb59390db53b28` |
| `es` | `d20f995de5a59ad88f29b0c3f1fb3184009d4fbf85611edc962e2fb345f1fcb8` |
| `se` | `b2ffccc9c313b4ba175a6f5b022934ef4cde6f5772942dd4a48c4cb4210d3cc1` |
| `transcript` | `9413b22880db61c0e9076a37b7b376d1dbfb90a496442f9abe314cb6141e4ae9` |
| `key_mac_to_pc` | `6e0ff8ffa694ad2d86c83ba3bc9a7397db191f028094befb19c113c5405da3ce` |
| `key_pc_to_mac` | `947a920044e76e86a21d8f999c9a122792509fb44ef7d0b5d996841a69a29bb1` |
| `plaintext_mac_to_pc` | `{"t":"sub","stats":true}` |
| `sealed_mac_to_pc_counter0` | `5de8616baea687513ee704c3e4d33ea34f9f8c71bbdf9f0b038d6de5b9be7b61fdf24f758eef2a02` |
| `sealed_mac_to_pc_counter1` | `ad993a0156da16348847fd38fbb673d5a82b39ec67a319d71bf9a9d991f4b77454a88ec3c18d7483` |
| `plaintext_pc_to_mac` | `{"t":"info","host":"PC"}` |
| `sealed_pc_to_mac_counter0` | `c69c2eaf86c00b75dd842633293df3b2bd682774143a7451d6b8e82ef08b5533c7b5c1f114eb4aad` |
| `pair_mac_nonce` | `000102030405060708090a0b0c0d0e0f` |
| `pair_pc_nonce` | `101112131415161718191a1b1c1d1e1f` |
| `pair_commitment` | `1758ef7b2c23e65e3ecbed32d01e4fecf5285409ca318d2dca671c0da2afadf1` |
| `pair_code` | `901965` |
| `pc_fingerprint` | `9eb747f6` |
