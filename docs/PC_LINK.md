# Halcyon Link protocol (version 1)

Halcyon Link is the small Windows tray app that lets Halcyon on a Mac show the PC's live
stats (the full-screen PC session) over the local network. The Mac only watches: it can't
change anything on the PC. This document is the contract
between the two apps: `windows/` (C++) and `Sources/HalcyonLink` (Swift). The test vectors
at the end are pinned by the tests on both sides.

## What it protects against

The two machines talk over a home network that may have other, possibly hostile, devices
on it. The design assumes an attacker who can read, change, drop, replay and inject any
packet on that network, and who can advertise fake services.

- **Nobody can read or change the traffic.** Every session frame is AES-256-GCM under keys
  from a fresh ephemeral P-256 key exchange, so recorded traffic stays safe even if a
  device's long-term key leaks later.
- **Nobody can connect without having been paired.** Each side holds a long-term P-256
  identity key and stores the other's public key at pairing. A session only starts when
  both sides prove they hold those keys.
- **Nobody can pair without the owner at both screens.** Pairing only works while the
  "Pair a Mac" window is open on the PC, and it needs a 12-digit code read off the Mac and
  typed into the PC. Both machines check the code themselves, so there is no "Allow" button
  to click by mistake, and the code can't be guessed offline.
- **A paired Mac can do very little.** It can read stats and change volumes, mutes and the
  default output device. It can read the PC's Claude Code token counts only if the PC's owner
  turned that on. There are no commands for files, programs, URLs, input or anything
  else, and the PC ignores what it doesn't know.
- **It never leaves the local network.** The PC only accepts peers on its own subnet and
  sends with a hop limit of 1, so the port is useless from the internet even if it gets
  forwarded by mistake. It never asks a router to open ports.

Out of scope: malware already running as the user on either machine, and denial of
service by someone on the same network (they can always jam it).

## Transport and discovery

- TCP. The PC listens on port **47110**, or any free port if that one is taken.
- The PC listens only while it has at least one paired Mac or its pairing window is open.
- DNS-SD (Bonjour) service type `_halcyonlink._tcp`, instance name = the PC's name.
  TXT record: `id` = the PC's key fingerprint, `v` = `1`. The Mac finds a paired PC by
  `id` and falls back to the address it last connected to. The fingerprint is a lookup
  hint only; trust comes from the keys.
- **Fingerprint** = first 4 bytes of SHA-256(public key), lowercase hex (8 characters).

### Local network only

The PC enforces this itself, on top of whatever the firewall does:

1. The listening socket uses IPv4 TTL 1 and IPv6 hop limit 1, so its replies die at the
   first router.
2. A connection is dropped at once, before a byte is read, unless the peer is loopback,
   IPv6 link-local, or inside the subnet of the local interface it arrived on.
3. The app never uses UPnP, NAT-PMP or any relay server.

## Frames

Every message is a frame: a 4-byte big-endian length, then that many bytes of payload.

- Length 0 is invalid. A frame over the limit ends the connection as soon as its header
  arrives, before anything is buffered.
- Limits: **Mac → PC** 4 KiB always. **PC → Mac** 8 KiB before the session starts, 1 MiB
  after.
- Before the session starts the payload is one UTF-8 JSON object. After, it is
  AES-256-GCM ciphertext followed by the 16-byte tag, and the plaintext is one JSON object.
- Every object has its type in `"t"`. Unknown types and unknown fields are ignored, so
  either side can add things later. Binary values are standard base64 with padding.

## Keys

- P-256 (secp256r1). Public keys are 65-byte uncompressed X9.63 points (`04 || X || Y`).
  Both sides reject anything that is not a valid point on the curve.
- ECDH output is the shared point's X coordinate as 32 big-endian bytes. Windows CNG's
  `BCRYPT_KDF_RAW_SECRET` returns it little-endian, so the PC reverses it.
- The Mac keeps its identity key in the Keychain, in the Secure Enclave when it can. The
  PC keeps its identity key and the list of paired Macs in a file encrypted with DPAPI for
  the signed-in Windows user.

## Pairing

Pairing introduces the two identity keys to each other. It is a short-authenticated-string
exchange (the commit-then-reveal scheme Bluetooth uses for numeric comparison), followed
by a confirmation keyed with a one-time secret that only travels by eye and keyboard.

The PC answers pairing messages only while its "Pair a Mac" window is open. Otherwise it
replies `{"t":"error","code":"not-pairing"}` and closes.

```
1. Mac → PC   {"t":"pair-hello","v":1,"id":PKmac,"name":"Peter's MacBook Pro"}
2. PC → Mac   {"t":"pair-commit","id":PKpc,"name":"DESKTOP-ABC","c":C}
                  Nb = 16 random bytes,  C = HMAC-SHA256(key: Nb, PKpc || PKmac)
3. Mac → PC   {"t":"pair-nonce","n":Na}          Na = 16 random bytes
4. PC → Mac   {"t":"pair-nonce","n":Nb}          the Mac checks C, and stops if it is wrong
```

Both now compute

```
T     = SHA-256("halcyon-pair" || PKmac || PKpc || Na || Nb)
check = (first 4 bytes of T as a big-endian integer) mod 1,000,000      6 digits
```

The Mac picks `secret`, 6 uniformly random digits, and shows the 12-digit code
`check || secret` (as three groups of four). The person types it into the PC.

```
5. PC         compares the first 6 digits with its own check. A mismatch means someone is
              in the middle: the PC shows that and sends pair-cancel. Otherwise it takes
              the last 6 digits as secret.
6. PC → Mac   {"t":"pair-confirm","m":HMAC-SHA256(key: T, "halcyon-pair-pc" || secret)}
7. Mac        checks m against its own secret. Wrong: pair-cancel. Right: it stores PKpc.
8. Mac → PC   {"t":"pair-confirm","m":HMAC-SHA256(key: T, "halcyon-pair-mac" || secret)}
9. PC         checks m, then stores PKmac. Both show "Paired".
```

`secret` is hashed as its 6 ASCII digits. All comparisons of MACs are constant-time.
Either side may send `{"t":"pair-cancel","code":…}` at any point, and a closed
connection cancels too. After pairing the Mac opens a new connection for the session.

Why this holds:

- **The PC can't be tricked into trusting the wrong Mac.** With someone in the middle the
  two sides hold different keys, so their `check` values differ unless the attacker gets
  lucky. The PC commits to `Nb` before it sees `Na` and the Mac sends `Na` before it sees
  `Nb`, so neither value can be steered: the chance is one in a million per attempt.
- **The Mac can't be tricked into trusting the wrong PC.** A fake PC has to send a valid
  `m`, which needs `secret`. The secret never goes over the network before step 6, and the
  real PC only uses it after its own check passed, which already rules out a middleman.
- **Nothing can be ground offline.** The code is never used as an encryption key, and the
  PC caps attempts (below), so an attacker gets a handful of one-in-a-million tries, each
  of which fails visibly on both screens.

Limits the PC enforces while pairing:

- One exchange at a time. While one is waiting for its code, other `pair-hello`s get
  `{"t":"error","code":"busy"}`.
- At most 3 exchanges each time the window is opened, then it stops accepting and asks
  for the window to be reopened.
- An exchange waits at most 2 minutes for the code. The first 6 digits may be retyped up
  to 3 times (they are not secret); a wrong last 6 digits ends the exchange.
- The window closes itself 5 minutes after it was opened.

## Session

```
1. Mac → PC   {"t":"hello","v":1,"id":PKmac,"e":EKmac}
2. PC → Mac   {"t":"hello","v":1,"id":PKpc,"e":EKpc}
```

`EK` are fresh ephemeral P-256 keys. The PC looks `PKmac` up in its paired list before it
does any cryptography; if it isn't there it replies
`{"t":"error","code":"unknown-device"}` and closes. A different `v` gets
`{"t":"error","code":"version"}`. The Mac aborts unless `PKpc` is exactly the key it
paired with.

```
ee = ECDH(ek_mac, EKpc)     es = ECDH(ek_mac, PKpc)     se = ECDH(sk_mac, EKpc)
   (the PC computes the same three as ECDH(ek_pc, EKmac), ECDH(sk_pc, EKmac), ECDH(ek_pc, PKmac))

transcript = SHA-256("halcyon-link-v1" || PKmac || EKmac || PKpc || EKpc)
okm        = HKDF-SHA256(ikm: ee || es || se, salt: transcript,
                         info: "halcyon-link-v1 keys", length: 64)
key Mac→PC = okm[0..32)      key PC→Mac = okm[32..64)
```

From here every frame is sealed: AES-256-GCM, nonce = 4 zero bytes followed by an 8-byte
big-endian counter, no associated data, payload = ciphertext || tag. Each direction has
its own key and its own counter starting at 0, incremented once per frame. A frame that
fails to open ends the connection, which also catches replayed, dropped and reordered
frames.

3. The PC sends `info` as its first sealed frame. Opening it proves to the Mac that the
   PC holds its identity key. The PC then sends nothing more until the Mac's first sealed
   frame opens, which proves the same about the Mac.

Timing: the hello must arrive within 3 seconds of connecting and the Mac's first sealed
frame within 5 more. The Mac pings every 5 seconds; the PC drops a session that has been
silent for 30. A second session from the same Mac replaces the first.

## Session messages

### PC → Mac

| type | when | fields |
| --- | --- | --- |
| `info` | first frame, and when it changes | `host`, `os`, `cpu`, `cores` (logical), `gpu`, `ram`, `vram` (bytes), and the hardware facts below |
| `stats` | about once a second while subscribed | below |
| `procs` | about every 2 seconds while subscribed | `list`: up to 60 of `{pid, name, cpu, mem, gpu?}` |
| `game` | while subscribed: on subscribe, then with each `stats` while a game is played and when its state changes | below |
| `claude` | while subscribed, when it changes (checked every 10 s) | below |
| `pong` | answers `ping` | `ts` echoed |

`stats` fields, all optional (a missing field means "not available on this PC"):
`cpu` (0…1), `cores` (array of 0…1), `cpuMHz`, `cpuTemp` (°C), `cpuPower` (W), `gpu` (0…1),
`gpuTemp`, `gpuMHz`, `gpuPower`, `gpuFan` (0…1), `vramUsed`, `vramTotal`, `ramUsed`,
`ramTotal` (bytes), `netRx`, `netTx`, `diskRead`, `diskWrite` (bytes per second), `uptime`
(seconds), `drives` (array of `{name, used, total}`), `sysPower` (W, the whole system),
`sysTemp` (°C, the hottest ACPI thermal zone), `battery` (0…1), `charging`, `batteryRate`
(W, negative while discharging), `onAC`, `processes`, `threads`, `handles`, `commit`,
`commitLimit`, `cached`, `pagedPool`, `nonpagedPool` (bytes), `gpuMemMHz`, `gpuMemBusy`,
`gpuEnc`, `gpuDec` (0…1), `gpuPowerLimit` (W), `temps` and `fans` (up to 64 each of
`{n, k, v}`: name, kind `c` CPU, `g` GPU, `d` drive, `b` board or `o` other, and °C or rpm),
`disks` (each physical disk: `{i, letters?, r, w, a, temp?}`, bytes per second, active 0…1,
°C), `nets` (each adapter that is up: `{name, kind, rx, tx, speed?, ip?}`, kind `w` Wi-Fi,
`e` Ethernet or `o` other, link speed in bits per second, and its private IPv4 address only).

`info` hardware facts, all optional: `cpuBaseMHz`, `physicalCores`, `sockets`, `l1`, `l2`,
`l3` (bytes), `virtualization`, `ramSpeed` (MT/s), `ramType`, `ramForm`, `ramSlots`,
`ramSlotsUsed`, `disks` (`{i, model, bus, ssd, size}`).

Temperatures and fans beyond the basics come from HWiNFO's shared memory when HWiNFO runs
with "Shared Memory Support" on; Halcyon Link only reads it.

Power and temperature are best effort and need no drivers: `cpuPower` and `sysPower` come
from the Energy Meter counters (RAPL `_PKG` and `_PSYS`, milliwatts) where Windows has them,
`sysPower` otherwise from the Power Meter counters, and `gpuPower` from NVML.

`power` is every part's draw (src/core/power.cpp): `{total, est, src, parts}` with `parts`
an array of `{n, k, w, e?}` (name, kind `cpu` `gpu` `mem` `disk` `fan` `board` `psu` `rest`,
watts, `e` true for an estimate). `src` says where the total comes from: `psu` (a power
supply that reports its input to HWiNFO), `battery` (its discharge), `psys` (the platform
meter), or `parts` (added up: CPU and GPU as measured, memory, drives, fans, the board and the
power supply's loss from typical figures, `est` true). With a measured total the parts are the
CPU, the GPU and `rest`, the difference.

`energy` is the watt-hours used since the PC started or woke: `{wh, peak, since, from, est}`,
`since` in Unix seconds, `from` `boot`, `wake` or `start` (Halcyon Link started more than 15
minutes after the PC did; the count starts then). The PC keeps counting every 10 seconds while
no one is subscribed (NVML and the power counters stay open for it, nothing else), notices
sleep by its two clocks drifting apart, and starts again at each wake.

`claude` (only for a Mac subscribed to it):

- With sharing off on the PC (the default): `{"t":"claude","shared":false}`.
- With it on (Halcyon Link › Settings › Claude Code): `shared: true`, `has` (Claude Code
  has transcripts), `hook` (the status line is connected), `days` and `hours` (arrays of
  `{d or h, m, i, o, w5?, w1?, r?, n}`: day as YYYYMMDD in the PC's local time or hours since
  1970, model id, input, output, 5-minute and 1-hour cache writes, cache reads, responses),
  `sessions` (up to 12 of the last week: `{id, p, m, s, l, w, i, o, w5?, w1?, r?, n}` with
  `p` the project folder's name, `s`/`l` started and last active in Unix seconds and `w`
  waiting for the person), and `limits` (`{five?, week?, at}` with `{p, r?}` = percent used
  and reset time, from Claude Code's status line).
- Only numbers, model ids, folder names and times. Never prompts, replies, file contents,
  paths, or anything from the Claude login. The Mac prices the tokens itself.

`game`: `state` is `off` (nobody asked), `denied` (Windows doesn't let Halcyon Link read
frame timings: the person must be in the Performance Log Users group, which Halcyon Link's
Settings › Games › Allow adds after a Windows prompt), `failed`, `idle` or `playing`. While
playing: `name`, `exe`, `pid`, `api`, `fps`, `avg`, `low1` and `low01` (1% and 0.1% lows
over the last minute), `ft` and `ftMax` (average and longest frame of the last interval,
ms), `stutters`, `frames` and `since` (Unix seconds). `last` (`{name, since, until, avg,
low1}`) describes the previous game. Frames are counted with ETW (DXGI, D3D9 and the
graphics kernel's present events) only while a Mac subscribes to `game`. A program counts
as the game after three seconds of presenting at least 15 frames a second in front; it
ends after five quiet seconds.

`procs`: `cpu` is 0…1 of the whole machine, `mem` is bytes, `gpu` is 0…1. Only the
executable's name is sent, never paths, command lines or window titles.

### Mac → PC

| type | fields |
| --- | --- |
| `sub` | `stats`, `procs`, `claude`, `game` booleans: what to stream from now on. The PC samples only what someone is watching. `every` (1…10, default 1): seconds between `stats` messages; `procs` come every `2 × every` seconds, at least 2. A Mac on a slow link asks for less. |
| `ping` | `ts` (any number; echoed) |

That is all a Mac can send. Older Macs' `set` (the volume mixer, removed) and anything else
is ignored. No message makes the PC do anything: there is no way to change settings, start
or stop programs, read or write files, open URLs, send input or run commands, and none will
be added to this channel.

## Abuse limits on the PC

- At most 8 connections at once and 2 per address; at most 6 new connections per address
  and 30 in total per 10 seconds. Extra connections are closed without a reply.
- An address that fails to authenticate 5 times in a minute is ignored for a minute, then
  for twice as long each time, up to 15 minutes.
- At most 200 frames a second from a Mac in a session.
- Removing a Mac from the list in the PC app ends its session at once and it can't
  reconnect without pairing again. The Mac can equally forget a PC.

## Errors

`{"t":"error","code":C,"message":"…"}` is only sent before the session starts. Codes:
`not-pairing`, `busy`, `unknown-device`, `version`, `bad-request`. `pair-cancel` carries
an optional `code`: `wrong-code`, `cancelled`, `timeout`.

## Test vectors

Generated by `windows/tools/link_reference.py` (Python `cryptography`) and checked by
`windows/tests` and `Tests/HalcyonLinkTests`. Private keys are raw 32-byte scalars;
everything is hex unless it is obviously text.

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
| `pair_transcript` | `cc9ded4df461183bb7712ce8ed9122c024a35a7e4d1c34cad7f8b6352a4887d0` |
| `pair_check` | `901965` |
| `pair_secret` | `357716` |
| `pair_code` (what the Mac shows) | `9019 6535 7716` |
| `pair_confirm_pc` | `720f75bd116f5060daeb46f98c43e17b30c31b86dcee9a2aaf4174f72072c01f` |
| `pair_confirm_mac` | `8a45d10fc25f3af436cefcb983c576a24aabf5f52bdf5b15c0f93ac5ea5b0940` |
| `pc_fingerprint` | `9eb747f6` |
| `mac_fingerprint` | `c2159f05` |

## Changing the protocol

Additive changes (new optional fields, new PC → Mac message types) need no version bump
because unknown things are ignored. Anything that changes the handshake, the pairing
exchange or the meaning of an existing field gets a new `v`, and both apps refuse a peer
with a different one. New Mac → PC commands need a review against the list in "What it
protects against" first.
