#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Make Resources/InstallerTemplate.dmg: the install window with its background and layout, without the app.

scripts/make_dmg.sh puts the app into a copy of it, so this runs by hand, after a change of the design or the icon,
on a Mac with a Retina display:

    python3 -m venv /tmp/dmg && /tmp/dmg/bin/pip install pillow ds_store mac_alias
    /tmp/dmg/bin/python scripts/gen_dmg_layout.py

The template is a whole volume because the Finder looks up the background by the volume's identity: the same
layout copied to a new volume shows no picture.
"""
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from ds_store import DSStore
from mac_alias import Alias, Bookmark
from PIL import Image

VOLUME = "Slipstream"
APP = "Slipstream.app"
RESOURCES = Path(__file__).resolve().parent.parent / "Resources"
TEMPLATE = RESOURCES / "InstallerTemplate.dmg"
SIZE = "120m"  # room for the app; unused space costs nothing once compressed
# Points. The Finder's window height includes its title bar.
WIDTH, HEIGHT, TITLE_BAR = 660, 500, 32
ICON = 112
APP_AT, FOLDER_AT = (190, 316), (470, 316)
CUT = 40  # the strip with the shot window's own buttons


def draw_background(folder, target):
    """The picture is a view of the app: SlipInstallerShots draws it with the app's own models and panes."""
    environment = os.environ | {"SLIP_SHOTS": str(folder), "SLIP_SHOTS_LIGHT": "1", "SLIP_SHOTS_ONLY": "Installer_Background"}
    subprocess.run(["xcrun", "swift", "test", "--no-parallel", "--filter", "SlipInstallerShots"],
                   check=True, cwd=RESOURCES.parent, env=environment)
    source = folder / "Installer_Background@2x.png"
    if not source.exists():
        raise SystemExit("The picture needs a Retina display.")
    shot = Image.open(source).convert("RGBA")
    # The shot has the window's round corners; the page's colour fills them.
    page = Image.new("RGBA", shot.size, shot.getpixel((shot.width // 2, 4)))
    page.alpha_composite(shot)
    large = page.convert("RGB").crop((0, 2 * CUT, 2 * WIDTH, 2 * (CUT + HEIGHT)))
    files = []
    for scale, picture in ((1, large.resize((WIDTH, HEIGHT), Image.LANCZOS)), (2, large)):
        path = folder / f"background-{scale}.png"
        picture.save(path, dpi=(72 * scale, 72 * scale))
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
