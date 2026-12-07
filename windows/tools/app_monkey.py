#!/usr/bin/env python3
"""Pokes the real Halcyon Link at random for a while, to shake out crashes and leaks.

It clicks, drags, scrolls and types all over both windows, switches pages, pairs nothing,
resizes and hides the window and opens the tray mixer, hundreds of times, then compares the
app's memory and handles with what they were a third of the way in.

The app is started with `--dry-run`, in which every control moves but nothing on the PC is
changed: no volume, mute, default output or "Start with Windows". Like app_check.py this
posts messages to the app's windows and gives the app its own data folder on 127.0.0.1.

    py -3 tools/app_monkey.py [--seconds 90] [--seed 1] [--exe build/HalcyonLink.exe]
"""
import argparse
import ctypes
import ctypes.wintypes
import os
import random
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from app_check import (NIN_SELECT, VK_ESCAPE, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MBUTTONUP, Window,  # noqa: E402
                       user32)

WM_LBUTTONDBLCLK = 0x0203
kernel32 = ctypes.windll.kernel32
psapi = ctypes.windll.psapi
user32.GetGuiResources.argtypes = [ctypes.c_void_p, ctypes.c_uint]

# The two controls that would end the run: Quit, and the switch that makes closing quit.
NEVER = ("set:quit", "set:tray")
KEYS = "0123456789" + chr(8) + chr(13)  # digits, Backspace and Enter


class Counters(ctypes.Structure):
    _fields_ = [("cb", ctypes.c_ulong), ("PageFaultCount", ctypes.c_ulong), ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t), ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t), ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t), ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t), ("PrivateUsage", ctypes.c_size_t)]


def usage(process) -> dict:
    """Private memory in MB, kernel handles, and GDI and USER objects of the app."""
    handle = ctypes.c_void_p(int(process._handle))
    counters = Counters()
    counters.cb = ctypes.sizeof(counters)
    psapi.GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb)
    handles = ctypes.c_ulong(0)
    kernel32.GetProcessHandleCount(handle, ctypes.byref(handles))
    return {"private MB": round(counters.PrivateUsage / (1 << 20), 1), "handles": handles.value,
            "GDI": user32.GetGuiResources(handle, 0), "USER": user32.GetGuiResources(handle, 1)}


def monkey(exe: str, folder: str, port: int, seconds: float, seed: int) -> int:
    rng = random.Random(seed)
    app = subprocess.Popen([exe, "--data-dir", folder, "--loopback", "--port", str(port), "--ui-map", "--dry-run"])
    main = Window("HalcyonLinkMain", os.path.join(folder, "ui-main.txt"), None)
    flyout = Window("HalcyonLinkFlyout", os.path.join(folder, "ui-flyout.txt"), None)
    try:
        if not main.shown() or not main.has("nav:mixer", 8):
            print("FAIL  the app did not open")
            return 1

        def tap(window, x, y, twice=False):
            window.move(x, y)
            for _ in range(2 if twice else 1):
                window.post(WM_LBUTTONDOWN, 1, x, y)
                time.sleep(rng.uniform(0.0, 0.04))
                window.post(WM_LBUTTONUP, 0, x, y)

        def press(window):
            """Clicks one of the controls the window says it has."""
            spots = {name: box for name, box in window.spots().items() if name not in NEVER and box[4]}
            if not spots:
                return
            name = rng.choice(sorted(spots))
            x, y, w, h, _ = spots[name]
            if name.endswith(":vol") or name == "sonar:chatmix":
                start, end = rng.random(), rng.random()
                window.move(x + w * start, y + h / 2)
                window.post(WM_LBUTTONDOWN, 1, x + w * start, y + h / 2)
                for step in range(1, 9):
                    time.sleep(0.008)
                    window.move(x + w * (start + (end - start) * step / 8), y + h / 2 + rng.uniform(-30, 30))
                window.post(WM_LBUTTONUP, 0, x + w * end, y + h / 2)
            else:
                tap(window, x + w * rng.random(), y + h * rng.random(), twice=rng.random() < 0.15)

        def anywhere(window, width, height):
            """A click, a drag or the wheel at a random place."""
            spots = window.spots()
            x, y = rng.uniform(0, width), rng.uniform(0, height)
            if any(n in spots and spots[n][0] - 8 <= x <= spots[n][0] + spots[n][2] + 8 and
                   spots[n][1] - 8 <= y <= spots[n][1] + spots[n][3] + 8 for n in NEVER):
                return
            roll = rng.random()
            if roll < 0.45:
                window.wheel(rng.choice((-4, -2, -1, 1, 1, 3)), x, y)
            elif roll < 0.60:
                window.move(x, y)
                time.sleep(0.12)  # at rest, so a slider under it takes the wheel
                window.wheel(rng.choice((-2, -1, 1, 2)), x, y)
            elif "set:quit" not in spots:  # a stale map of the Settings page is not worth the risk
                tap(window, x, y, twice=rng.random() < 0.2)

        def resize():
            main.place(rng.randint(40, 400), rng.randint(40, 200), rng.randint(820, 1500), rng.randint(520, 1000))

        def hide_and_show():
            main.close()  # to the tray
            time.sleep(rng.uniform(0.05, 0.5))
            main.tray(WM_LBUTTONDBLCLK)

        def tray_mixer():
            if not flyout.visible():
                main.tray(NIN_SELECT)
                time.sleep(rng.uniform(0.35, 0.8))
            for _ in range(rng.randint(1, 8)):
                if rng.random() < 0.6:
                    press(flyout)
                else:
                    anywhere(flyout, 360, flyout.client_height())
                time.sleep(rng.uniform(0.02, 0.2))
            if rng.random() < 0.5:
                flyout.key(VK_ESCAPE)
            time.sleep(0.35)  # the app ignores a tray click that comes right after the mixer closed

        time.sleep(3)
        start = usage(app)
        actions, deadline, steady = 0, time.monotonic() + seconds, None
        while time.monotonic() < deadline:
            if app.poll() is not None:
                print("FAIL  the app went away after %d actions, exit code %s (seed %d)" % (actions, app.returncode, seed))
                return 1
            if not main.visible():
                main.tray(WM_LBUTTONDBLCLK)
                time.sleep(0.3)
            roll = rng.random()
            if roll < 0.38:
                press(main)
            elif roll < 0.66:
                anywhere(main, 1100, 760)
            elif roll < 0.74:
                main.type("".join(rng.choice(KEYS) for _ in range(rng.randint(1, 14))))
            elif roll < 0.80:
                resize()
            elif roll < 0.85:
                hide_and_show()
            elif roll < 0.88:
                main.tray(WM_MBUTTONUP)
            else:
                tray_mixer()
            actions += 1
            time.sleep(rng.uniform(0.0, 0.12))
            # Memory settles after everything has been seen once: measure growth from a third in.
            if steady is None and time.monotonic() > deadline - seconds * 2 / 3:
                steady = usage(app)

        flyout.key(VK_ESCAPE)
        if not main.visible():
            main.tray(WM_LBUTTONDBLCLK)
            time.sleep(0.4)
        main.place(120, 80, 1060, 740)
        time.sleep(0.3)
        if "pair:cancel" in main.spots():
            main.click("pair:cancel")
        main.click("nav:mixer")
        time.sleep(1.5)
        end = usage(app)
        steady = steady or start
        print("%d actions in %.0f s (seed %d)" % (actions, seconds, seed))
        print("at the start      ", start)
        print("a third of the way", steady)
        print("at the end        ", end)
        failed = 0
        if app.poll() is not None:
            print("FAIL  the app went away at the end, exit code %s" % app.returncode)
            failed += 1
        for what, most in (("private MB", 12), ("handles", 40), ("GDI", 10), ("USER", 10)):
            if end[what] - steady[what] > most:
                print("FAIL  %s grew from %s to %s" % (what, steady[what], end[what]))
                failed += 1
        subprocess.run([exe, "--data-dir", folder, "--quit"], check=False)
        try:
            app.wait(5)
        except subprocess.TimeoutExpired:
            pass
        if app.poll() != 0:
            print("FAIL  the app did not quit cleanly: %s" % app.poll())
            failed += 1
        print("ok" if not failed else "%d problems" % failed)
        return 1 if failed else 0
    finally:
        if app.poll() is None:
            app.kill()


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--exe", default=os.path.join(here, "..", "build", "HalcyonLink.exe"))
    parser.add_argument("--port", type=int, default=47393)
    parser.add_argument("--seconds", type=float, default=90)
    parser.add_argument("--seed", type=int, default=int(time.time()) % 100000)
    arguments = parser.parse_args()
    folder = tempfile.mkdtemp(prefix="halcyon-link-monkey-")
    try:
        return monkey(os.path.abspath(arguments.exe), folder, arguments.port, arguments.seconds, arguments.seed)
    finally:
        time.sleep(0.3)
        shutil.rmtree(folder, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
