#!/usr/bin/env python3
"""Drives the real Halcyon Link on this PC, the way a person and their Mac would.

It clicks through the pages, pairs a pretend Mac by typing the code into "Pair a Mac",
checks what that Mac then receives from the real samplers and the real mixer, nudges one
app's volume from each side and puts it back, and removes the Mac again.

Mouse and keyboard messages are posted straight to the app's windows, so the real pointer
is left alone. The app runs with its own data folder on 127.0.0.1: the PC's real key and
paired Macs are not touched and no firewall prompt appears. The one thing it does touch is
the volume of one app (System sounds when there is one), by three percent, for a moment.

    py -3 tools/app_check.py [--exe build/HalcyonLink.exe] [--shots <folder>]

Needs the `cryptography` package, like mac_sim.py. Pictures are saved as .bmp, and as .png
too when this Python or the `python` on the PATH has Pillow.
"""
import argparse
import ctypes
import ctypes.wintypes
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from mac_sim import Checks, Mac, Pairing, Session, Wire  # noqa: E402

user32 = ctypes.windll.user32
user32.FindWindowW.restype = ctypes.c_void_p
user32.FindWindowW.argtypes = [ctypes.c_wchar_p, ctypes.c_wchar_p]
user32.PostMessageW.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_size_t, ctypes.c_ssize_t]
user32.IsWindowVisible.argtypes = [ctypes.c_void_p]
user32.ClientToScreen.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
user32.GetClientRect.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
user32.GetWindowRect.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
user32.RegisterHotKey.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint, ctypes.c_uint]
user32.UnregisterHotKey.argtypes = [ctypes.c_void_p, ctypes.c_int]
user32.SetWindowPos.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                                ctypes.c_uint]
user32.GetDC.restype = ctypes.c_void_p
user32.GetDC.argtypes = [ctypes.c_void_p]
user32.ReleaseDC.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
gdi32 = ctypes.windll.gdi32
gdi32.CreateCompatibleDC.restype = ctypes.c_void_p
gdi32.CreateCompatibleDC.argtypes = [ctypes.c_void_p]
gdi32.CreateCompatibleBitmap.restype = ctypes.c_void_p
gdi32.CreateCompatibleBitmap.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
gdi32.SelectObject.restype = ctypes.c_void_p
gdi32.SelectObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
gdi32.BitBlt.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_void_p,
                         ctypes.c_int, ctypes.c_int, ctypes.c_uint]
gdi32.GetDIBits.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint, ctypes.c_uint, ctypes.c_void_p,
                            ctypes.c_void_p, ctypes.c_uint]
gdi32.DeleteObject.argtypes = [ctypes.c_void_p]
gdi32.DeleteDC.argtypes = [ctypes.c_void_p]


def grab(left: int, top: int, width: int, height: int, path: str):
    """Saves that part of the screen as a .bmp, quickly enough to catch an animation midway."""
    screen = user32.GetDC(None)
    memory = gdi32.CreateCompatibleDC(screen)
    bitmap = gdi32.CreateCompatibleBitmap(screen, width, height)
    gdi32.SelectObject(memory, bitmap)
    gdi32.BitBlt(memory, 0, 0, width, height, screen, left, top, 0x00CC0020)
    header = struct.pack("<IiiHHIIiiII", 40, width, -height, 1, 32, 0, 0, 0, 0, 0, 0)
    info = ctypes.create_string_buffer(header, 40)
    pixels = ctypes.create_string_buffer(width * height * 4)
    gdi32.GetDIBits(memory, bitmap, 0, height, pixels, info, 0)
    gdi32.DeleteObject(bitmap)
    gdi32.DeleteDC(memory)
    user32.ReleaseDC(None, screen)
    with open(path, "wb") as file:
        file.write(b"BM" + struct.pack("<IHHI", 54 + len(pixels.raw), 0, 0, 54) + header + pixels.raw)

WM_CLOSE, WM_KEYDOWN, WM_CHAR = 0x0010, 0x0100, 0x0102
WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEWHEEL = 0x0200, 0x0201, 0x0202, 0x020A
WM_MBUTTONUP, WM_TRAY, NIN_SELECT, VK_ESCAPE, WM_HOTKEY = 0x0208, 0x8000 + 2, 0x0400, 0x1B, 0x0312


class Window:
    """One of the app's windows, found by its class, with the map of its controls."""

    def __init__(self, window_class: str, map_file: str, shots):
        self.window_class = window_class
        self.map_file = map_file
        self.shots = shots

    @property
    def hwnd(self):
        return user32.FindWindowW(self.window_class, None)

    def visible(self) -> bool:
        return bool(self.hwnd) and bool(user32.IsWindowVisible(self.hwnd))

    def shown(self, timeout: float = 8.0) -> bool:
        """Waits for the window to be on screen."""
        deadline = time.monotonic() + timeout
        while not self.visible() and time.monotonic() < deadline:
            time.sleep(0.05)
        return self.visible()

    def spots(self) -> dict:
        """Control id -> (x, y, width, height, reachable), in the window's own pixels."""
        found = {}
        try:
            with open(self.map_file, encoding="utf-8") as file:
                for line in file:
                    parts = line.rsplit(" ", 5)
                    if len(parts) == 6:
                        found[parts[0]] = (*[float(p) for p in parts[1:5]], parts[5].strip() == "1")
        except OSError:
            pass
        return found

    def wait(self, test, timeout: float = 4.0) -> dict:
        """The map once `test(map)` holds, or the last one seen when it never does."""
        deadline = time.monotonic() + timeout
        while True:
            spots = self.spots()
            if test(spots) or time.monotonic() > deadline:
                return spots
            time.sleep(0.03)

    def has(self, control: str, timeout: float = 4.0) -> bool:
        return control in self.wait(lambda s: control in s, timeout)

    def post(self, message: int, wparam: int, x: float, y: float):
        user32.PostMessageW(self.hwnd, message, wparam, (int(y) << 16) | (int(x) & 0xFFFF))

    def move(self, x: float, y: float):
        self.post(WM_MOUSEMOVE, 0, x, y)

    def middle(self, control: str):
        x, y, w, h, _ = self.wait(lambda s: control in s)[control]
        return x + w / 2, y + h / 2

    def hover(self, control: str):
        self.move(*self.middle(control))

    def click(self, control: str):
        x, y = self.middle(control)
        self.move(x, y)
        time.sleep(0.05)
        self.post(WM_LBUTTONDOWN, 1, x, y)
        time.sleep(0.05)
        self.post(WM_LBUTTONUP, 0, x, y)
        time.sleep(0.05)

    def drag_slider(self, control: str, start: float, end: float, steps: int = 20):
        """Presses the slider where the value `start` is and drags to `end` (both 0...1)."""
        x, y, w, h, _ = self.spots()[control]
        at = lambda value: x + 8 + value * (w - 16)  # noqa: E731, the slider's own mapping
        self.move(at(start), y + h / 2)
        time.sleep(0.05)
        self.post(WM_LBUTTONDOWN, 1, at(start), y + h / 2)
        for step in range(1, steps + 1):
            time.sleep(0.012)
            self.move(at(start + (end - start) * step / steps), y + h / 2)
        time.sleep(0.05)
        self.post(WM_LBUTTONUP, 0, at(end), y + h / 2)

    def wheel(self, notches: int, x: float = 600, y: float = 400):
        self.move(x, y)
        user32.PostMessageW(self.hwnd, WM_MOUSEWHEEL, (notches * 120) << 16 & 0xFFFFFFFF, 0)

    def wheel_at_rest(self, notches: int, x: float, y: float):
        """The wheel after the pointer has sat still for a moment, as a hand does it."""
        self.move(x, y)
        time.sleep(0.15)
        user32.PostMessageW(self.hwnd, WM_MOUSEWHEEL, (notches * 120) << 16 & 0xFFFFFFFF, 0)

    def key(self, code: int):
        user32.PostMessageW(self.hwnd, WM_KEYDOWN, code, 0)

    def tray(self, event: int):
        """What the tray icon tells the main window: a click, a middle click."""
        user32.PostMessageW(self.hwnd, WM_TRAY, 0, event)

    def client_height(self) -> int:
        size = ctypes.wintypes.RECT()
        user32.GetClientRect(self.hwnd, ctypes.byref(size))
        return size.bottom

    def place(self, left: int, top: int, width: int, height: int):
        user32.SetWindowPos(self.hwnd, None, left, top, width, height, 0x0014)  # no z-order change, no activation

    def frame(self):
        box = ctypes.wintypes.RECT()
        user32.GetWindowRect(self.hwnd, ctypes.byref(box))
        return box.left, box.top, box.right - box.left, box.bottom - box.top

    def type(self, text: str):
        for character in text:
            user32.PostMessageW(self.hwnd, WM_CHAR, ord(character), 0)
            time.sleep(0.01)

    def close(self):
        user32.PostMessageW(self.hwnd, WM_CLOSE, 0, 0)

    def snap(self, name: str):
        """Saves a picture of the window as it is on screen right now."""
        if not self.shots or not self.visible():
            return
        size = ctypes.wintypes.RECT()
        user32.GetClientRect(self.hwnd, ctypes.byref(size))
        corner = ctypes.wintypes.POINT(0, 0)
        user32.ClientToScreen(self.hwnd, ctypes.byref(corner))
        grab(corner.x, corner.y, size.right, size.bottom, os.path.join(self.shots, name + ".bmp"))


def volume_of(audio: dict, session_id: str):
    return next((s["volume"] for s in audio.get("sessions", []) if s.get("id") == session_id), None)


def latest_audio(session, known: dict, wait: float = 0.4) -> dict:
    """The newest state of the mixer that the Mac has been sent: `known` unless more arrived."""
    deadline = time.monotonic() + wait
    while True:
        left = deadline - time.monotonic()
        if left <= 0:
            return known
        try:
            message = session.read(left)
        except TimeoutError:
            return known
        if message is None:
            return known
        if message.get("t") == "audio":
            known = message


def scenario(check: Checks, exe: str, folder: str, port: int, shots, apps: list):
    def launch(*more):
        app = subprocess.Popen([exe, "--data-dir", folder, "--loopback", "--port", str(port), "--ui-map", *more])
        apps.append(app)
        return app

    main = Window("HalcyonLinkMain", os.path.join(folder, "ui-main.txt"), shots)
    flyout = Window("HalcyonLinkFlyout", os.path.join(folder, "ui-flyout.txt"), shots)

    # --- the window and its pages
    app = launch("--page", "mixer")
    spots = main.wait(lambda s: any(c.endswith(":vol") for c in s), 8)
    sliders = [c for c in spots if c.endswith(":vol")]
    check("the window opens on the mixer, with a slider for each thing it lists", main.visible() and len(sliders) >= 1,
          sorted(spots))
    time.sleep(0.6)
    main.snap("1-mixer")
    main.hover("nav:system")
    time.sleep(0.25)
    main.snap("2-hover")
    main.click("nav:system")
    time.sleep(0.04)
    main.snap("3-page-change-early")
    spots = main.wait(lambda s: "procs:sort0" in s)
    check("clicking System shows the system page", "procs:sort0" in spots and not any(c.endswith(":vol") for c in spots),
          sorted(spots))
    time.sleep(1.5)
    main.snap("4-system")
    before = main.spots().get("procs:sort0")
    main.wheel(-3)
    time.sleep(0.05)
    midway = main.spots().get("procs:sort0")
    moved = main.wait(lambda s: s.get("procs:sort0") and before and s["procs:sort0"][1] <= before[1] - 150, 2).get("procs:sort0")
    check("the wheel scrolls the page, gliding rather than jumping",
          bool(before and moved) and moved[1] <= before[1] - 150 and midway is not None and moved[1] <= midway[1] <= before[1],
          (before, midway, moved))
    main.snap("5-system-scrolled")

    main.click("nav:settings")
    check("clicking Settings shows the settings page",
          main.has("set:tray") and main.has("set:autostart") and main.has("set:hotkey"))
    time.sleep(0.4)
    main.snap("6-settings")
    settings_file = os.path.join(folder, "settings.json")

    def saved(setting: str):
        try:
            with open(settings_file, encoding="utf-8") as file:
                return json.load(file).get(setting)
        except (OSError, ValueError):
            return None

    main.click("set:tray")
    time.sleep(0.4)
    off = saved("closeToTray")
    main.click("set:tray")
    time.sleep(0.4)
    check("a setting is saved when its switch is clicked, and again when it is clicked back",
          off is False and saved("closeToTray") is True, (off, saved("closeToTray")))

    # --- the shortcut for the tray mixer. Nobody else can have Ctrl+Alt+M while the app does.
    def shortcut_is_free() -> bool:
        if not user32.RegisterHotKey(None, 0x4C, 0x0001 | 0x0002, 0x4D):
            return False
        user32.UnregisterHotKey(None, 0x4C)
        return True

    if not shortcut_is_free():
        print("skip  another program on this PC already has Ctrl+Alt+M")
    else:
        main.click("set:hotkey")
        time.sleep(0.4)
        check("turning the shortcut on takes Ctrl+Alt+M, and the choice is saved",
              not shortcut_is_free() and saved("mixerShortcut") is True, saved("mixerShortcut"))
        user32.PostMessageW(main.hwnd, WM_HOTKEY, 1, 0)
        check("the shortcut opens the tray mixer", flyout.shown(3))
        time.sleep(0.5)
        user32.PostMessageW(main.hwnd, WM_HOTKEY, 1, 0)
        time.sleep(0.5)
        check("and puts it away again", not flyout.visible())
        main.click("set:hotkey")
        time.sleep(0.4)
        check("turning it off gives the shortcut back", shortcut_is_free() and saved("mixerShortcut") is False,
              saved("mixerShortcut"))

    # --- pairing, typed into the window
    main.click("nav:link")
    check("the Link page offers to pair a Mac", main.has("pair:open"))
    refused = False
    try:
        Wire(port).close()
    except OSError:
        refused = True
    Wire.recent.clear()
    check("nothing listens before Pair a Mac is opened", refused)
    main.click("pair:open")
    check("Pair a Mac opens and waits", main.has("pair:cancel"))
    time.sleep(0.3)
    main.snap("7-pair-waiting")

    mac = Mac("Test MacBook")
    pairing = Pairing(mac, port)
    check("the Mac reaches the app and gets its commitment", pairing.refused is None and pairing.committed, pairing.refused)
    time.sleep(0.3)
    main.snap("8-pair-asks-for-code")
    wrong_check = "%06d" % ((int(pairing.check) + 1) % 1_000_000)
    main.type(wrong_check + pairing.secret)
    check("the app takes the code as it is typed and offers to pair", main.has("pair:go"))
    time.sleep(0.2)
    main.snap("8-pair-code-typed")
    main.click("pair:go")
    time.sleep(0.5)
    spots = main.spots()
    check("a mistyped code is refused and taken away, ready for another try",
          "pair:cancel" in spots and "pair:go" not in spots and "mac:remove:" + mac.fingerprint not in spots, sorted(spots))
    main.snap("9-pair-wrong-code")
    main.type(pairing.code + "\r")  # the refused code was cleared; Enter is as good as the button
    check("the right code gives the Mac a proof it accepts", pairing.pc_proof_is_right(), pairing.pc_confirm)
    pairing.confirm()
    removal = "mac:remove:" + mac.fingerprint
    check("the Mac appears in the list of paired Macs", main.has(removal))
    mac.pc_key = pairing.pc_key
    pairing.wire.close()
    time.sleep(0.4)
    main.snap("10-paired")

    # --- what a paired Mac receives from the real PC
    session = Session(mac, port)
    info = session.read() if session.ok else None
    check("the Mac connects and is told about this PC",
          bool(info) and info.get("host", "").upper() == os.environ.get("COMPUTERNAME", "").upper() and info.get("cores", 0) >= 1,
          info)
    session.send({"t": "sub", "stats": True, "procs": True, "audio": True, "levels": True})
    audio = session.expect("audio") or {}
    stats = session.expect("stats", timeout=6) or {}
    procs = session.expect("procs", timeout=8) or {}
    check("live stats arrive and make sense",
          0 <= stats.get("cpu", -1) <= 1 and stats.get("ramTotal", 0) > 1 << 30 and
          0 < stats.get("ramUsed", 0) <= stats["ramTotal"] and len(stats.get("cores", [])) == info.get("cores"), stats)
    check("the process list arrives", len(procs.get("list", [])) >= 5 and all("name" in p for p in procs["list"]),
          procs.get("list", [])[:3])
    check("its first list already says which programs are busy", any(p.get("cpu", 0) > 0 for p in procs.get("list", [])),
          procs.get("list", [])[:3])
    devices, sessions = audio.get("devices", []), audio.get("sessions", [])
    check("the mixer arrives, with one default output",
          bool(devices) and sum(1 for d in devices if d.get("default")) == 1 and
          all(0 <= d["volume"] <= 1 for d in devices) and all(0 <= s["volume"] <= 1 for s in sessions),
          [d.get("name") for d in devices])
    session.send({"t": "sub", "stats": True, "audio": True})
    time.sleep(0.5)
    main.snap("11-linked")
    state = audio  # the newest mixer the Mac has been sent

    # --- one volume, moved from each side and put back
    target = next((s for s in sessions if s.get("name") == "System sounds"), sessions[0] if sessions else None)
    if target is None:
        print("skip  no app has a volume to move on this PC right now")
    else:
        main.click("nav:mixer")
        slider = "app:" + target["id"] + ":vol"
        original = target["volume"]
        nudged = round(original - 0.03 if original > 0.5 else original + 0.03, 3)
        session.send({"t": "set", "target": "session", "id": target["id"], "volume": nudged})
        seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - nudged) < 0.006)
        check("a volume changed from the Mac is applied by Windows and reported back", seen is not None)
        state = seen or state
        time.sleep(0.5)
        main.snap("12-volume-from-mac")
        spots = main.spots()
        if slider in spots and spots[slider][4]:
            dragged = round(nudged - 0.04 if nudged > 0.5 else nudged + 0.04, 3)
            main.drag_slider(slider, nudged, dragged)
            seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - dragged) < 0.02)
            check("a slider dragged on the PC reaches the Mac", seen is not None, volume_of(seen or {}, target["id"]))
            state = seen or state
            time.sleep(0.3)
            main.snap("13-volume-from-pc")
        else:
            print("skip  the slider for " + target["name"] + " is not on screen")
        time.sleep(0.8)  # past the moment in which the slider still shows what was dragged
        spots = main.spots()
        if slider in spots and spots[slider][4]:
            x, y, w, h, _ = spots[slider]
            state = latest_audio(session, state)
            base = volume_of(state, target["id"])
            notches = -2 if base > 0.5 else 2
            wheeled = round(base + notches * 0.02, 2)
            main.wheel_at_rest(notches, x + w / 2, y + h / 2)
            seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - wheeled) < 0.011)
            check("the wheel over a slider moves it two percent a notch", seen is not None,
                  (base, wheeled, volume_of(latest_audio(session, state), target["id"])))
            time.sleep(0.8)
        session.send({"t": "set", "target": "session", "id": target["id"], "volume": original})
        seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - original) < 0.006)
        check("the volume is back where it was", seen is not None)
        state = seen or state

    # --- the tray icon
    def muted_of(message):
        return next((d.get("muted") for d in message.get("devices", []) if d.get("default")), None)

    state = latest_audio(session, state)
    was_muted = muted_of(state)
    main.tray(WM_MBUTTONUP)
    flipped = session.expect("audio", lambda m: muted_of(m) == (not was_muted))
    main.tray(WM_MBUTTONUP)
    back = session.expect("audio", lambda m: muted_of(m) == was_muted)
    if back is None:  # never leave the PC's sound the other way round
        for device in state.get("devices", []):
            if device.get("default"):
                session.send({"t": "set", "target": "device", "id": device["id"], "muted": bool(was_muted)})
    check("a middle click on the tray icon mutes the sound, and another brings it back",
          flipped is not None and back is not None, was_muted)

    # --- the tray mixer, with the Mac still watching
    main.close()
    time.sleep(0.6)
    check("closing the window keeps the app running in the tray", not main.visible() and app.poll() is None)
    main.tray(NIN_SELECT)
    spots = flyout.wait(lambda s: any(c.endswith(":vol") for c in s), 6)
    check("a click on the tray icon opens the tray mixer", flyout.visible() and any(c.endswith(":vol") for c in spots),
          sorted(spots))
    time.sleep(0.6)
    flyout.snap("15-flyout")
    row = "app:" + target["id"] + ":vol" if target else None
    if row and row in spots and spots[row][4]:
        x, y, w, h, _ = spots[row]
        state = latest_audio(session, state)
        base = volume_of(state, target["id"])
        notches = -1 if base > 0.5 else 1
        wheeled = round(base + notches * 0.02, 2)
        flyout.wheel_at_rest(notches, x + w / 2, y - 10)  # on the row's name, above the slider itself
        seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - wheeled) < 0.011)
        check("in the tray mixer the wheel works anywhere on a row", seen is not None,
              (base, wheeled, volume_of(latest_audio(session, state), target["id"])))
        time.sleep(0.3)
        flyout.snap("16-flyout-wheel")
        session.send({"t": "set", "target": "session", "id": target["id"], "volume": original})
        seen = session.expect("audio", lambda m: abs((volume_of(m, target["id"]) or -1) - original) < 0.006)
        check("and that volume is back where it was too", seen is not None)
    else:
        print("skip  no row to try the wheel on in the tray mixer")

    def outputs(spots):
        return [c for c in spots if c.startswith("out:")]

    if "fly:outputs" in spots:
        tall = flyout.client_height()
        flyout.click("fly:outputs")
        opened = flyout.wait(lambda s: outputs(s))
        time.sleep(0.5)
        check("Switch output unfolds the other outputs, and the tray mixer grows to fit",
              bool(outputs(opened)) and flyout.client_height() > tall, (outputs(opened), tall, flyout.client_height()))
        flyout.snap("17-flyout-switch-output")
        flyout.click("fly:outputs")
        check("and folds away again", not outputs(flyout.wait(lambda s: not outputs(s))))
        flyout.click("fly:outputs")
        flyout.wait(lambda s: outputs(s))
    else:
        print("skip  this PC has one output, so there is nothing to switch to")
    flyout.key(VK_ESCAPE)
    time.sleep(0.5)
    check("Esc puts the tray mixer away", not flyout.visible())
    main.tray(NIN_SELECT)
    spots = flyout.wait(lambda s: "fly:open" in s and not outputs(s))
    check("it comes back folded up", flyout.visible() and not outputs(spots), outputs(spots))
    time.sleep(0.3)
    flyout.click("fly:open")
    check("its button opens the full window", bool(main.wait(lambda s: "nav:mixer" in s)) and main.visible())
    time.sleep(0.3)

    # --- removing the Mac
    main.click("nav:link")
    main.has(removal)
    main.click(removal)
    time.sleep(0.3)
    main.snap("14-remove-asks")
    main.click(removal)
    check("removing the Mac in the window ends its session", session.wire.ends())
    session.wire.close()
    check("the Mac is gone from the list", removal not in main.wait(lambda s: removal not in s))
    again = Session(mac, port) if not _refuses(port) else None
    check("the removed Mac can't connect again", again is None or not again.ok, None if again is None else again.hello)

    # --- the window remembers where it was left
    def quit_app(running):
        subprocess.run([exe, "--data-dir", folder, "--quit"], check=False)
        try:
            running.wait(5)
        except subprocess.TimeoutExpired:
            pass
        return running.poll() is not None

    main.place(180, 140, 1180, 800)
    time.sleep(0.3)
    placed = main.frame()
    check("the app quits when asked", quit_app(app))
    app = launch("--page", "settings")
    main.wait(lambda s: "set:tray" in s, 8)
    time.sleep(0.6)
    check("the window opens where it was left", main.visible() and main.frame() == placed, (placed, main.frame()))
    main.snap("18-settings")
    check("the app quits again", quit_app(app))

    # --- started the way Windows starts it, plus the tray mixer
    app = launch("--tray", "--flyout")
    flyout.shown()  # the map on disk is still the one from the run before
    time.sleep(0.5)
    spots = flyout.wait(lambda s: any(c.endswith(":vol") for c in s), 8)
    check("started in the tray, only the tray mixer shows",
          flyout.visible() and not main.visible() and any(c.endswith(":vol") for c in spots), sorted(spots))
    first = next((c for c in spots if c.endswith(":vol")), None)
    if first:
        flyout.hover(first)
        time.sleep(0.3)
        flyout.snap("19-flyout-hover")
    check("and it quits", quit_app(app))


def _refuses(port: int) -> bool:
    try:
        import socket
        socket.create_connection(("127.0.0.1", port), timeout=3).close()
        return False
    except OSError:
        return True


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--exe", default=os.path.join(here, "..", "build", "HalcyonLink.exe"))
    parser.add_argument("--port", type=int, default=47392)
    parser.add_argument("--shots", help="a folder for pictures of each step")
    arguments = parser.parse_args()
    if arguments.shots:
        os.makedirs(arguments.shots, exist_ok=True)

    folder = tempfile.mkdtemp(prefix="halcyon-link-app-")
    check = Checks()
    apps = []
    try:
        scenario(check, os.path.abspath(arguments.exe), folder, arguments.port, arguments.shots, apps)
    finally:
        for app in apps:
            if app.poll() is None:
                app.kill()
        time.sleep(0.3)
        shutil.rmtree(folder, ignore_errors=True)
    if arguments.shots:
        convert = ("import glob, os, sys\nfrom PIL import Image\n"
                   "for path in glob.glob(os.path.join(sys.argv[1], '*.bmp')):\n"
                   "    Image.open(path).convert('RGB').save(path[:-4] + '.png')\n")
        # By its full path: a bare "python" would find this Python's own folder first.
        for python in (sys.executable, shutil.which("python")):
            if python and subprocess.run([python, "-c", convert, arguments.shots], check=False,
                                         capture_output=True).returncode == 0:
                break
    print("\n%d checks, %d failed" % (check.count, check.failed))
    return 1 if check.failed else 0


if __name__ == "__main__":
    sys.exit(main())
