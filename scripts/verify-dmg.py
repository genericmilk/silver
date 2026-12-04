"""Verify the packaged app and Finder layout, then eject the image."""

import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys

from ds_store import DSStore
from mac_alias import Alias

image = Path(sys.argv[1]).resolve()
attached = plistlib.loads(subprocess.check_output([
    "hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", str(image)
]))
mount = Path(next(item["mount-point"] for item in attached["system-entities"] if "mount-point" in item))
try:
    app = mount / "Silver.app"
    source = Path(__file__).resolve().parent.parent / "build/universal/Build/Products/Release/Silver.app"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    for relative in ["Contents/MacOS/Silver", "Contents/Helpers/git-lfs"]:
        assert hashlib.sha256((app / relative).read_bytes()).digest() == hashlib.sha256((source / relative).read_bytes()).digest(), relative
        archs = subprocess.check_output(["lipo", "-archs", str(app / relative)], text=True).split()
        assert set(archs) == {"arm64", "x86_64"}, archs
    assert os.readlink(mount / "Applications") == "/Applications"
    assert (mount / ".background.tiff").is_file()
    with DSStore.open(str(mount / ".DS_Store"), "r") as store:
        assert store["Silver.app"]["Iloc"] == (180, 220)
        assert store["Applications"]["Iloc"] == (460, 220)
        settings = store["."]["icvp"]
        assert settings["backgroundType"] == 2
        assert Alias.from_bytes(settings["backgroundImageAlias"]).target.filename == ".background.tiff"
    print("Verified packaged app signature, universal binaries, Applications shortcut and background layout.")
finally:
    subprocess.run(["hdiutil", "detach", str(mount)], check=True)
