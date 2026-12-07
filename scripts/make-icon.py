#!/usr/bin/env python3
"""Builds Resources/AppIcon.png and Resources/AppIcon.icns from assets/brand/halcyon-icon.svg.

The SVG is the master. A Chromium-based browser (Chrome, Edge or Chromium) renders it at
1024 x 1024 in headless mode, and Pillow scales it down for each size the .icns holds.
Works on macOS, Windows and Linux.

    python3 scripts/make-icon.py                 # finds a browser by itself
    python3 scripts/make-icon.py --browser PATH  # or names one
    python3 scripts/make-icon.py --png icon.png  # or starts from a 1024 PNG made elsewhere

The artwork follows the macOS icon grid: an 824 pt superellipse body centred on the 1024
canvas, opaque to its edge, with no shadow outside it. macOS 26 draws icons that don't fit
that shape inside a grey frame.
"""
import argparse
import io
import os
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile

from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parent.parent
SVG = ROOT / "assets" / "brand" / "halcyon-icon.svg"
PNG_OUT = ROOT / "Resources" / "AppIcon.png"
ICNS_OUT = ROOT / "Resources" / "AppIcon.icns"

# (type, pixel size). icp4/icp5 are the PNG kinds of the 16 and 32 point icons.
ICNS_ENTRIES = [
    ("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128), ("ic13", 256),
    ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024),
]

BROWSERS = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    "google-chrome", "chromium", "chromium-browser", "microsoft-edge",
]


def find_browser(explicit):
    for candidate in ([explicit] if explicit else BROWSERS):
        if candidate and (os.path.isfile(candidate) or shutil.which(candidate)):
            return shutil.which(candidate) or candidate
    sys.exit("No Chrome, Edge or Chromium found. Pass --browser PATH, or --png with a 1024 render.")


def render_svg(browser, svg, size=1024):
    with tempfile.TemporaryDirectory() as tmp:
        out = pathlib.Path(tmp) / "icon.png"
        subprocess.run([
            browser, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
            f"--user-data-dir={tmp}", "--default-background-color=00000000",
            f"--window-size={size},{size}", f"--screenshot={out}", svg.as_uri(),
        ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        if not out.exists():
            sys.exit(f"{browser} didn't render {svg}")
        return Image.open(out).convert("RGBA").copy()


def scaled(image, size):
    if image.size == (size, size):
        return image
    # Scale with premultiplied alpha, so the transparent corners don't bleed dark fringes.
    return image.convert("RGBa").resize((size, size), Image.LANCZOS).convert("RGBA")


def png_bytes(image):
    buffer = io.BytesIO()
    image.save(buffer, format="PNG", optimize=True)
    return buffer.getvalue()


def write_icns(master, path):
    chunks = b""
    for kind, size in ICNS_ENTRIES:
        data = png_bytes(scaled(master, size))
        chunks += kind.encode("ascii") + struct.pack(">I", len(data) + 8) + data
    path.write_bytes(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--browser", help="path to Chrome, Edge or Chromium")
    parser.add_argument("--png", type=pathlib.Path, help="use this 1024 x 1024 PNG instead of rendering the SVG")
    args = parser.parse_args()

    if args.png:
        master = Image.open(args.png).convert("RGBA")
    else:
        master = render_svg(find_browser(args.browser), SVG)
    if master.size != (1024, 1024):
        sys.exit(f"expected a 1024 x 1024 image, got {master.size}")

    master.save(PNG_OUT, optimize=True)
    write_icns(master, ICNS_OUT)
    print(f"wrote {PNG_OUT.relative_to(ROOT)} and {ICNS_OUT.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
