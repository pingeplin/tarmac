"""Writes packaging/dmg/window.DS_Store: how Finder shows the volume of the .dmg.

Run by hand when the window changes; scripts/dmg.sh copies the committed file. The
background is found by the volume's name and the path, so a change of either, or of
an item's name, needs a new file (spec 2612.0007, D11).

    python3 -m venv <dir> && <dir>/bin/pip install ds_store==1.3.1 mac_alias==2.2.2
    <dir>/bin/python scripts/dmg-window.py

The picture is one TIFF of two PNGs, 600x400 and 1200x800:
tiffutil -cathidpicheck background.png background@2x.png -out background.tiff
"""

from datetime import datetime, timezone
from pathlib import Path

from ds_store import DSStore
from mac_alias import (
    ALIAS_FIXED_DISK,
    ALIAS_HFS_VOLUME_SIGNATURE,
    ALIAS_KIND_FILE,
    Alias,
    TargetInfo,
    VolumeInfo,
)

VOLUME = "Tarmac"
CONTENT = (600, 400)
TITLE_BAR = 28
ICON_SIZE = 128
PLACES = {"Tarmac.app": (150, 180), "Applications": (450, 180)}
COLOR = (0x70, 0x77, 0x7E)
OUT = Path(__file__).resolve().parent.parent / "packaging/dmg/window.DS_Store"

# Finder does not compare the ids and dates; fixed ones give the same bytes each run.
DATE = datetime(2026, 1, 1, tzinfo=timezone.utc)
NO_ID = b"\0\0\0\0"

background = Alias(
    volume=VolumeInfo(
        VOLUME, DATE, ALIAS_HFS_VOLUME_SIGNATURE, ALIAS_FIXED_DISK, 0, b"\0\0",
        posix_path=f"/Volumes/{VOLUME}",
    ),
    target=TargetInfo(
        ALIAS_KIND_FILE, "background.tiff", 0, 0, DATE, NO_ID, NO_ID,
        folder_name=".background",
        carbon_path=f"{VOLUME}:.background:background.tiff",
        posix_path="/.background/background.tiff",
    ),
)

OUT.unlink(missing_ok=True)
with DSStore.open(str(OUT), "w+") as store:
    window = store["."]
    window["vSrn"] = ("long", 1)
    window["icvl"] = ("type", b"icnv")
    window["bwsp"] = {
        "WindowBounds": f"{{{{200, 200}}, {{{CONTENT[0]}, {CONTENT[1] + TITLE_BAR}}}}}",
        "ContainerShowSidebar": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 0,
    }
    window["icvp"] = {
        "viewOptionsVersion": 1,
        "arrangeBy": "none",
        "backgroundType": 2,
        "backgroundImageAlias": background.to_bytes(),
        "backgroundColorRed": COLOR[0] / 255,
        "backgroundColorGreen": COLOR[1] / 255,
        "backgroundColorBlue": COLOR[2] / 255,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(ICON_SIZE),
        "labelOnBottom": True,
        "showIconPreview": False,
        "showItemInfo": False,
        "textSize": 13.0,
    }
    for name, place in PLACES.items():
        store[name]["Iloc"] = place
