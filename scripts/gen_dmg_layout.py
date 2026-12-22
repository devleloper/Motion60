#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Make Resources/InstallerTemplate.dmg: the install window with its background and layout, without the app.

scripts/make_dmg.sh puts the app into a copy of it, so this runs by hand, after a change of the design or the icon:

    python3 -m venv /tmp/dmg && /tmp/dmg/bin/pip install numpy pillow ds_store mac_alias
    /tmp/dmg/bin/python scripts/gen_dmg_layout.py

The template is a whole volume because the Finder looks up the background by the volume's identity: the same
layout copied to a new volume shows no picture.
"""
import math
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from ds_store import DSStore
from mac_alias import Alias, Bookmark
from PIL import Image, ImageDraw, ImageFilter

VOLUME = "Slipstream"
APP = "Slipstream.app"
RESOURCES = Path(__file__).resolve().parent.parent / "Resources"
TEMPLATE = RESOURCES / "InstallerTemplate.dmg"
SIZE = "120m"  # room for the app; unused space costs nothing once compressed
# Points. The Finder's window height includes its title bar.
WIDTH, HEIGHT, TITLE_BAR = 660, 420, 32
ICON = 128
APP_AT, FOLDER_AT = (176, 196), (484, 196)
SMOOTH = 4  # supersampling


def smoothstep(a, b, x):
    t = np.clip((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)


def blurred(values, sigma):
    reach = int(3 * sigma)
    kernel = np.exp(-(np.arange(-reach, reach + 1) / sigma) ** 2 / 2)
    return np.convolve(np.pad(values, reach, mode="edge"), kernel / kernel.sum(), mode="valid")


def background(scale):
    """The streams part around the app and close up behind it, towards the Applications folder."""
    k = scale * SMOOTH
    size = (WIDTH * k, HEIGHT * k)
    top, bottom = np.array([255, 255, 255]), np.array([233, 241, 254])
    ramp = np.linspace(0, 1, size[1])[:, None, None]
    page = Image.fromarray(np.broadcast_to(top + (bottom - top) * ramp, (size[1], size[0], 3)).astype("uint8"))

    x = np.arange(-20, WIDTH + 21, 1.0)
    start, widest, end = APP_AT[0] - 170, APP_AT[0], APP_AT[0] + 200
    rise = np.where(x < widest, (x - widest) / (widest - start), (x - widest) / (end - widest))
    body = 112 * np.where(np.abs(rise) < 1, (1 + np.cos(math.pi * np.clip(rise, -1, 1))) / 2, 0)
    wake = smoothstep(widest, end, x)
    thick = 20 - 10 * wake
    inner = blurred(np.maximum(30 - 19 * wake, body + 14), 14)
    outer = blurred(np.maximum(76 - 43 * wake, inner + thick + 10 - 2 * wake), 18)

    mask = Image.new("L", size, 0)
    draw = ImageDraw.Draw(mask)
    centre = APP_AT[1] + 12  # the icon together with its name
    for offset in (inner, outer):
        for sign in (1, -1):
            y = centre + sign * offset
            edge = [(px * k, py * k) for px, py in zip(x, y - thick / 2)]
            edge += [(px * k, py * k) for px, py in zip(x[::-1], (y + thick / 2)[::-1])]
            draw.polygon(edge, fill=255)
    # Faint at the window's edge, strongest between the two icons, gone before the folder.
    strength = (0.16 + 0.74 * smoothstep(150, 345, x)) * (1 - smoothstep(352, 412, x))
    across = np.interp(np.arange(size[0]) / k, x, strength)
    alpha = (np.asarray(mask) * across[None, :]).astype("uint8")

    blue = np.linspace(0, 1, size[0])[None, :, None]
    left, right = np.array([97, 165, 255]), np.array([36, 107, 253])
    colour = np.broadcast_to(left + (right - left) * blue, (size[1], size[0], 3)).astype("uint8")
    page.paste(Image.fromarray(colour), (0, 0), Image.fromarray(alpha))
    return page.resize((WIDTH * scale, HEIGHT * scale), Image.LANCZOS)


def draw_background(folder, target):
    files = []
    for scale in (1, 2):
        path = folder / f"background{'@2x' if scale == 2 else ''}.png"
        background(scale).save(path, dpi=(72 * scale, 72 * scale))
        files.append(str(path))
    subprocess.run(["tiffutil", "-cathidpicheck", *files, "-out", str(target)], check=True)


def write_layout(target, picture):
    with DSStore.open(str(target), "w+") as store:
        store["."]["bwsp"] = {
            "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False,
            "ShowSidebar": False, "ContainerShowSidebar": False, "PreviewPaneVisibility": False,
            "WindowBounds": f"{{{{240, 240}}, {{{WIDTH}, {HEIGHT + TITLE_BAR}}}}}",
        }
        store["."]["icvp"] = {
            "viewOptionsVersion": 1, "backgroundType": 2,
            "backgroundImageAlias": Alias.for_file(str(picture)).to_bytes(),
            "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
            "iconSize": float(ICON), "textSize": 13.0, "labelOnBottom": True, "arrangeBy": "none",
            "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
            "showIconPreview": True, "showItemInfo": False, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        }
        store["."]["pBBk"] = Bookmark.for_file(str(picture))
        store["."]["vSrn"] = ("long", 1)
        store[APP]["Iloc"] = APP_AT
        store["Applications"]["Iloc"] = FOLDER_AT
        # Out of the window for people whose Finder shows hidden files.
        for index, hidden in enumerate((".background", ".DS_Store", ".VolumeIcon.icns", ".fseventsd")):
            store[hidden]["Iloc"] = (120 + 140 * index, HEIGHT + 200)


def hdiutil(*arguments):
    subprocess.run(["hdiutil", *map(str, arguments)], check=True)


def main():
    mount = Path("/Volumes") / VOLUME
    if mount.exists():
        raise SystemExit(f"Eject {mount} first.")
    with tempfile.TemporaryDirectory(prefix="slipstream-dmg-") as temp:
        folder = Path(temp)
        hdiutil("create", "-quiet", "-size", SIZE, "-volname", VOLUME, "-fs", "HFS+", folder / "draft.dmg")
        hdiutil("attach", "-quiet", "-nobrowse", "-noautoopen", folder / "draft.dmg")
        try:
            (mount / ".background").mkdir()
            picture = mount / ".background" / "background.tiff"
            draw_background(folder, picture)
            (mount / "Applications").symlink_to("/Applications")
            shutil.copyfile(RESOURCES / "AppIcon.icns", mount / ".VolumeIcon.icns")
            # The flag that makes the Finder show the volume's own icon.
            subprocess.run(["xattr", "-wx", "com.apple.FinderInfo", "0" * 16 + "0400" + "0" * 44, mount], check=True)
            write_layout(mount / ".DS_Store", picture)
        finally:
            hdiutil("detach", "-quiet", mount)
        TEMPLATE.unlink(missing_ok=True)
        hdiutil("convert", "-quiet", folder / "draft.dmg", "-format", "ULFO", "-o", TEMPLATE)
    print(f"Wrote {TEMPLATE}")


if __name__ == "__main__":
    main()
