#!/usr/bin/env python3
"""Plays the Mac against a real Halcyon Link server, end to end over TCP on 127.0.0.1.

It starts build/link_host.exe (the real key store and the real network server, with a
made-up mixer behind them), pairs with it the way a person would, by typing the code the
Mac shows into the PC, and then checks what a paired Mac can do and what nobody else can.

    py -3.13 tools/mac_sim.py [--host build/link_host.exe] [--port 47391]

Needs the `cryptography` package. It takes about a minute, because it keeps to the PC's
limit on new connections instead of switching the limit off.
"""
import argparse
import base64
import collections
import hmac
import json
import os
import secrets
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from cryptography.hazmat.primitives.asymmetric import ec  # noqa: E402

import link_reference as ref  # noqa: E402


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def unb64(text: str) -> bytes:
    return base64.b64decode(text, validate=True)


class Wire:
    """One TCP connection to the PC, in frames."""

    recent = collections.deque()  # when the last few connections were opened

    def __init__(self, port: int):
        # The PC takes six new connections from an address in ten seconds. Stay under that,
        # so that a connection it turns away means what the test thinks it means.
        while len(Wire.recent) >= 5:
            wait = Wire.recent[0] + 10.5 - time.monotonic()
            if wait > 0:
                time.sleep(wait)
            Wire.recent.popleft()
        Wire.recent.append(time.monotonic())
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=3)
        self.buffer = b""

    def send(self, payload: bytes) -> bool:
        try:
            self.sock.sendall(struct.pack(">I", len(payload)) + payload)
            return True
        except OSError:
            return False

    def send_json(self, message: dict) -> bool:
        return self.send(json.dumps(message, separators=(",", ":")).encode())

    def read(self, timeout: float = 3.0):
        """The next frame. None when the PC ended the connection. TimeoutError when nothing came."""
        deadline = time.monotonic() + timeout
        while True:
            if len(self.buffer) >= 4:
                (length,) = struct.unpack(">I", self.buffer[:4])
                if len(self.buffer) >= 4 + length:
                    frame, self.buffer = self.buffer[4:4 + length], self.buffer[4 + length:]
                    return frame
            left = deadline - time.monotonic()
            if left <= 0:
                raise TimeoutError
            self.sock.settimeout(left)
            try:
                chunk = self.sock.recv(65536)
            except TimeoutError:
                raise
            except OSError:
                return None
            if not chunk:
                return None
            self.buffer += chunk

    def read_json(self, timeout: float = 3.0):
        try:
            frame = self.read(timeout)
        except TimeoutError:
            return None
        return None if frame is None else json.loads(frame)

    def ends(self, timeout: float = 3.0) -> bool:
        """True when the PC ends the connection within `timeout`. Frames already on their way are skipped."""
        deadline = time.monotonic() + timeout
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                return False
            try:
                if self.read(left) is None:
                    return True
            except TimeoutError:
                return False

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


class Mac:
    def __init__(self, name: str):
        self.name = name
        self.key = ec.generate_private_key(ec.SECP256R1())
        self.public = ref.public_bytes(self.key)
        self.fingerprint = ref.fingerprint(self.public)
        self.pc_key = None  # set once paired


class Pairing:
    """The Mac's side of pairing, up to the point where it shows its code."""

    def __init__(self, mac: Mac, port: int):
        self.mac = mac
        self.wire = Wire(port)
        self.refused = None
        self.pc_confirm = None
        self.wire.send_json({"t": "pair-hello", "v": 1, "id": b64(mac.public), "name": mac.name})
        commit = self.wire.read_json()
        if not commit or commit.get("t") != "pair-commit":
            self.refused = commit or {}
            return
        self.pc_key = unb64(commit["id"])
        mac_nonce = secrets.token_bytes(16)
        self.wire.send_json({"t": "pair-nonce", "n": b64(mac_nonce)})
        reveal = self.wire.read_json() or {}
        pc_nonce = unb64(reveal.get("n", ""))
        # What a Mac checks before it shows any code: the PC chose its nonce before seeing ours.
        self.committed = hmac.compare_digest(ref.commitment(pc_nonce, self.pc_key, mac.public), unb64(commit["c"]))
        self.transcript = ref.pair_transcript(mac.public, self.pc_key, mac_nonce, pc_nonce)
        self.check = ref.check_code(self.transcript)
        self.secret = "%06d" % secrets.randbelow(1_000_000)
        self.code = self.check + self.secret

    def pc_proof_is_right(self) -> bool:
        self.pc_confirm = self.wire.read_json()
        if not self.pc_confirm or self.pc_confirm.get("t") != "pair-confirm":
            return False
        expected = ref.pair_confirm(self.transcript, ref.PAIR_PC_LABEL, self.secret)
        return hmac.compare_digest(unb64(self.pc_confirm["m"]), expected)

    def confirm(self):
        proof = ref.pair_confirm(self.transcript, ref.PAIR_MAC_LABEL, self.secret)
        self.wire.send_json({"t": "pair-confirm", "m": b64(proof)})


class Session:
    """The Mac's side of a session: the hello exchange, then sealed frames."""

    def __init__(self, mac: Mac, port: int):
        self.wire = Wire(port)
        self.sent = self.received = 0
        ephemeral = ec.generate_private_key(ec.SECP256R1())
        ephemeral_public = ref.public_bytes(ephemeral)
        self.wire.send_json({"t": "hello", "v": 1, "id": b64(mac.public), "e": b64(ephemeral_public)})
        self.hello = self.wire.read_json()
        self.ok = bool(self.hello) and self.hello.get("t") == "hello"
        if not self.ok:
            return
        self.pc_key, pc_ephemeral = unb64(self.hello["id"]), unb64(self.hello["e"])
        ee = ref.ecdh(ephemeral, pc_ephemeral)
        es = ref.ecdh(ephemeral, self.pc_key)
        se = ref.ecdh(mac.key, pc_ephemeral)
        _, self.key_out, self.key_in = ref.session_keys(ee, es, se, mac.public, ephemeral_public, self.pc_key,
                                                        pc_ephemeral)

    def seal(self, message: dict) -> bytes:
        sealed = ref.seal(self.key_out, self.sent, json.dumps(message, separators=(",", ":")).encode())
        self.sent += 1
        return sealed

    def send(self, message: dict):
        self.wire.send(self.seal(message))

    def read(self, timeout: float = 3.0):
        """The next message, opened with the session key. None when the PC ended the connection."""
        frame = self.wire.read(timeout)
        if frame is None:
            return None
        plain = ref.open_(self.key_in, self.received, frame)  # raises when the PC is not who it should be
        self.received += 1
        return json.loads(plain)

    def expect(self, kind: str, where=None, timeout: float = 4.0):
        """The next message of this type that `where` accepts. Others are skipped."""
        deadline = time.monotonic() + timeout
        while True:
            left = deadline - time.monotonic()
            if left <= 0:
                return None
            try:
                message = self.read(left)
            except TimeoutError:
                return None
            if message is None:
                return None
            if message.get("t") == kind and (where is None or where(message)):
                return message


class Host:
    """link_host.exe, and the person sitting at the PC."""

    def __init__(self, exe: str, folder: str, port: int):
        self.process = subprocess.Popen([exe, "--data-dir", folder, "--port", str(port)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, text=True, encoding="utf-8")

    def ask(self, command: str = "status") -> dict:
        self.process.stdin.write(command + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("link_host stopped")
        return json.loads(line)

    def until(self, test, timeout: float = 4.0) -> dict:
        deadline = time.monotonic() + timeout
        while True:
            status = self.ask()
            if test(status) or time.monotonic() > deadline:
                return status
            time.sleep(0.05)

    def quit(self):
        try:
            self.process.stdin.write("quit\n")
            self.process.stdin.flush()
            self.process.wait(5)
        except (OSError, subprocess.TimeoutExpired):
            self.process.kill()


class Checks:
    def __init__(self):
        self.count = self.failed = 0

    def __call__(self, what: str, ok, detail=None):
        self.count += 1
        if ok:
            print("ok    " + what)
        else:
            self.failed += 1
            print("FAIL  " + what + ("" if detail is None else "   <- " + repr(detail)))
        sys.stdout.flush()


def refused(port: int) -> bool:
    try:
        socket.create_connection(("127.0.0.1", port), timeout=3).close()
        return False
    except OSError:
        return True


def device(audio: dict, device_id: str) -> dict:
    return next((d for d in audio.get("devices", []) if d.get("id") == device_id), {})


def channel(audio: dict, channel_id: str) -> dict:
    return next((c for c in audio.get("sonar", {}).get("channels", []) if c.get("id") == channel_id), {})


def is_error(message, code: str) -> bool:
    return bool(message) and message.get("t") == "error" and message.get("code") == code


def scenario(check: Checks, exe: str, folder: str, wanted_port: int, hosts: list):
    host = Host(exe, folder, wanted_port)
    hosts.append(host)

    # --- before anything is paired
    status = host.ask()
    pc_fingerprint = status["identity"]
    check("nothing listens before a Mac is paired", not status["listening"] and refused(wanted_port), status)

    host.ask("pair")
    status = host.until(lambda s: s["listening"])
    check("opening Pair a Mac starts listening", status["listening"] and status["pair"] == "waiting", status)
    port = status["port"]

    # --- people who were never paired
    stranger = Mac("Stranger")
    attempt = Session(stranger, port)
    check("a Mac that was never paired is turned away before any key agreement",
          is_error(attempt.hello, "unknown-device") and attempt.wire.ends(), attempt.hello)
    attempt.wire.close()

    wire = Wire(port)
    wire.sock.sendall(struct.pack(">I", 1 << 20) + b"x" * 64)
    check("an oversized frame ends the connection from its header alone", wire.ends())
    wire.close()

    wire = Wire(port)
    wire.send_json({"t": "set", "target": "session", "id": "app-1", "volume": 0})
    reply = wire.read_json()
    check("a command from a peer that has not authenticated is refused",
          (reply is None or reply.get("t") == "error") and wire.ends() and host.ask()["commands"] == 0, reply)
    wire.close()

    # --- pairing with the wrong code
    mac = Mac("Test Mac")
    pairing = Pairing(mac, port)
    check("the PC commits to its nonce before it sees the Mac's", pairing.refused is None and pairing.committed,
          pairing.refused)
    status = host.until(lambda s: s["pair"] == "enter-code")
    check("the PC asks for the code and names the Mac",
          status["pair"] == "enter-code" and status["mac"] == "Test Mac" and status["tries"] == 3, status)
    wrong_secret = "%06d" % ((int(pairing.secret) + 1) % 1_000_000)
    host.ask("code " + pairing.check + wrong_secret)
    check("a wrong code gives the Mac a proof it can tell is wrong",
          not pairing.pc_proof_is_right() and pairing.pc_confirm is not None, pairing.pc_confirm)
    pairing.confirm()  # a dishonest Mac carries on regardless
    status = host.until(lambda s: s["pair"] in ("waiting", "failed"))
    check("the PC refuses a Mac when the code typed was not the one it showed",
          status["macs"] == [] and status["pair"] in ("waiting", "failed") and "wrong" in status["note"], status)
    pairing.wire.close()

    # --- pairing properly
    host.ask("pair")  # the person opens the window again
    host.until(lambda s: s["pair"] == "waiting")
    pairing = Pairing(mac, port)
    host.until(lambda s: s["pair"] == "enter-code")
    wrong_check = "%06d" % ((int(pairing.check) + 1) % 1_000_000)
    host.ask("code " + wrong_check + pairing.secret)
    status = host.until(lambda s: s["tries"] == 2)
    check("a mistyped first half can be typed again", status["pair"] == "enter-code" and status["tries"] == 2, status)
    host.ask("code " + pairing.code)
    check("the right code gives the Mac a proof it accepts", pairing.pc_proof_is_right(), pairing.pc_confirm)
    pairing.confirm()
    status = host.until(lambda s: s["pair"] == "done")
    check("both sides are paired", status["pair"] == "done" and status["macs"] == [mac.fingerprint], status)
    check("the key the Mac stored is the PC's own", ref.fingerprint(pairing.pc_key) == pc_fingerprint)
    mac.pc_key = pairing.pc_key
    pairing.wire.close()

    # --- a session
    session = Session(mac, port)
    check("a paired Mac gets the hello of the PC it paired with", session.ok and session.pc_key == mac.pc_key,
          session.hello)
    info = session.read()
    check("the first sealed frame is the PC's info", bool(info) and info.get("t") == "info" and info.get("host") == "TEST-PC",
          info)
    try:
        extra = session.wire.read(0.6)
    except TimeoutError:
        extra = "nothing"
    check("the PC says nothing more until the Mac has proved its key",
          extra == "nothing" and host.ask()["sessions"] == [], extra)

    session.send({"t": "sub", "stats": True, "procs": True, "audio": True, "levels": True})
    audio = session.expect("audio") or {}
    check("the mixer arrives on subscribing, with the app's icon",
          bool(audio.get("sessions")) and audio["sessions"][0].get("icon") and device(audio, "out-1").get("default"),
          audio)
    check("stats arrive", session.expect("stats") is not None)
    check("the process list arrives", session.expect("procs") is not None)
    check("levels arrive", session.expect("levels") is not None)
    status = host.ask()
    check("the PC knows its session and what is being watched",
          status["sessions"] == [mac.fingerprint] and status["demand"] == "stats,procs,audio,levels", status)
    session.send({"t": "sub", "stats": True, "audio": True})
    session.send({"t": "ping", "ts": 42})
    check("a ping is answered", session.expect("pong", lambda m: m.get("ts") == 42) is not None)

    # --- the one command
    session.send({"t": "set", "target": "session", "id": "app-1", "volume": 0.25})
    audio = session.expect("audio", lambda m: m["sessions"][0]["volume"] == 0.25)
    check("a volume change comes back as the PC's new state", audio is not None)
    check("an icon is only sent once in a connection", audio is not None and "icon" not in audio["sessions"][0], audio)
    session.send({"t": "set", "target": "session", "id": "app-1", "volume": 7, "muted": True})
    audio = session.expect("audio", lambda m: m["sessions"][0]["muted"])
    check("a volume out of range is clamped", audio is not None and audio["sessions"][0]["volume"] == 1, audio)

    before = host.ask()
    session.send({"t": "set", "target": "session", "id": "nope", "volume": 0})
    session.send({"t": "set", "target": "file", "id": "win.ini", "volume": 0})
    session.send({"t": "set", "target": "session", "id": "C:\\Windows\\win.ini", "volume": 0})
    session.send({"t": "set", "target": "session", "id": "app-1", "volume": "loud"})
    session.send({"t": "run", "cmd": "calc.exe"})
    session.send({"t": "ping", "ts": 7})
    pong = session.expect("pong", lambda m: m.get("ts") == 7)
    after = host.ask()
    check("unknown ids, targets and message types do nothing",
          pong is not None and after["commands"] == before["commands"] and after["dropped"] == before["dropped"] + 1,
          after)

    session.send({"t": "set", "target": "device", "id": "out-2", "default": True, "volume": 0.4})
    audio = session.expect("audio", lambda m: device(m, "out-2").get("default"))
    check("the default output can be changed",
          audio is not None and device(audio, "out-2")["volume"] == 0.4 and not device(audio, "out-1")["default"], audio)
    session.send({"t": "set", "target": "sonar", "id": "game", "muted": True})
    session.send({"t": "set", "target": "chatmix", "value": 5})
    audio = session.expect("audio", lambda m: m["sonar"]["chatMix"] == 1)
    check("Sonar channels and ChatMix can be changed", audio is not None and channel(audio, "game").get("muted"), audio)

    # --- one session per Mac, and frames that were tampered with
    second = Session(mac, port)
    second.read()
    second.send({"t": "sub", "audio": True})
    audio = second.expect("audio") or {"sessions": [{}]}
    check("a new connection gets the PC's current values, and the icons again",
          audio["sessions"][0].get("volume") == 1 and audio["sessions"][0].get("muted") and
          audio["sessions"][0].get("icon"), audio)
    check("a new session from the same Mac replaces its old one", session.wire.ends())
    session.wire.close()
    changed = bytearray(second.seal({"t": "ping", "ts": 1}))
    changed[5] ^= 1
    second.wire.send(bytes(changed))
    check("a frame that was changed on the way ends the session", second.wire.ends())
    second.wire.close()

    third = Session(mac, port)
    third.read()
    frame = third.seal({"t": "ping", "ts": 9})
    third.wire.send(frame)
    pong = third.expect("pong")
    third.wire.send(frame)
    check("a frame that is sent twice ends the session", pong is not None and third.wire.ends())
    third.wire.close()
    status = host.until(lambda s: s["sessions"] == [] and s["demand"] == "")
    check("with no Mac connected nothing is sampled", status["sessions"] == [] and status["demand"] == "", status)

    # --- the keys survive a restart, and only in encrypted form
    host.quit()
    hosts.clear()
    with open(os.path.join(folder, "keys.bin"), "rb") as file:
        stored = file.read()
    readable = [mac.public, mac.public[1:33], b64(mac.public).encode(), mac.public.hex().encode(), b"Test Mac",
                "Test Mac".encode("utf-16-le")]
    check("the key file holds nothing readable", len(stored) > 100 and not any(part in stored for part in readable))

    host = Host(exe, folder, wanted_port)
    hosts.append(host)
    Wire.recent.clear()  # a new process counts connections from zero
    status = host.until(lambda s: s["listening"])
    check("after a restart the PC has the same key and still knows its Mac",
          status["identity"] == pc_fingerprint and status["macs"] == [mac.fingerprint] and status["listening"] and
          status["pair"] == "closed", status)
    port = status["port"]
    session = Session(mac, port)
    info = session.read() if session.ok else None
    session.send({"t": "sub", "audio": True})
    status = host.until(lambda s: s["sessions"] == [mac.fingerprint])
    check("the Mac connects again without pairing", bool(info) and status["sessions"] == [mac.fingerprint], status)

    other = Mac("Other Mac")
    pairing = Pairing(other, port)
    check("pairing is refused while Pair a Mac is closed", is_error(pairing.refused, "not-pairing"), pairing.refused)
    pairing.wire.close()

    # --- limits
    idle = Wire(port)
    started = time.monotonic()
    extra = Wire(port)
    check("a third connection from one address is closed at once", extra.ends(1.5))
    extra.close()
    check("a connection that never says hello is dropped after three seconds",
          idle.ends(6) and 2 <= time.monotonic() - started <= 5, time.monotonic() - started)
    idle.close()

    # --- removing a Mac
    host.ask("revoke " + mac.fingerprint)
    check("removing the Mac ends its session at once", session.wire.ends())
    session.wire.close()
    status = host.until(lambda s: s["macs"] == [] and not s["listening"])
    check("with no Mac left the PC stops listening",
          status["macs"] == [] and not status["listening"] and refused(port), status)
    host.ask("pair")
    status = host.until(lambda s: s["listening"])
    port = status["port"]
    again = Session(mac, port)
    check("a removed Mac can't come back without pairing", is_error(again.hello, "unknown-device"), again.hello)
    again.wire.ends()
    again.wire.close()

    # --- an address that keeps failing
    answered = 0
    for _ in range(6):
        attempt = Session(stranger, port)
        if attempt.hello is None:
            break
        answered += 1
        attempt.wire.ends()
        attempt.wire.close()
        time.sleep(0.3)  # the PC counts a failure when the connection is gone
    check("an address that keeps failing is ignored", attempt.hello is None and 1 <= answered <= 5, answered)
    attempt.wire.close()
    host.ask("cancel")
    host.ask("pair")
    status = host.until(lambda s: s["listening"])
    attempt = Session(stranger, status["port"])
    check("opening Pair a Mac at the PC lifts the block", is_error(attempt.hello, "unknown-device"), attempt.hello)
    attempt.wire.close()


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--host", default=os.path.join(here, "..", "build", "link_host.exe"))
    parser.add_argument("--port", type=int, default=47391)
    arguments = parser.parse_args()

    folder = tempfile.mkdtemp(prefix="halcyon-link-test-")
    check = Checks()
    hosts = []
    try:
        scenario(check, os.path.abspath(arguments.host), folder, arguments.port, hosts)
    finally:
        for host in hosts:
            host.quit()
        shutil.rmtree(folder, ignore_errors=True)
    print("\n%d checks, %d failed" % (check.count, check.failed))
    return 1 if check.failed else 0


if __name__ == "__main__":
    sys.exit(main())
