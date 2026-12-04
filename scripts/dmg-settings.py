"""Finder layout for the shareable Silver installer."""

from pathlib import Path

# build-dmg.sh runs dmgbuild from the repository root.
root = Path.cwd()
app = root / "build/universal/Build/Products/Release/Silver.app"

format = "UDZO"
filesystem = "HFS+"
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(root / "docs/silver.icns")
background = str(root / "build/dmg-art/background.tiff")
window_rect = ((160, 160), (640, 400))
default_view = "icon-view"
show_toolbar = False
show_status_bar = False
show_tab_view = False
show_pathbar = False
show_sidebar = False
include_icon_view_settings = True
include_list_view_settings = False
icon_size = 88
text_size = 13
label_pos = "bottom"
arrange_by = None
# Keep the signed app bundle free of FinderInfo extended attributes.
icon_locations = {"Silver.app": (180, 220), "Applications": (460, 220)}
