"""Pinned, reproducible Finder presentation for the Thozha Beta 3 disk image."""
import os
from pathlib import Path

application = Path(os.environ["THOZHA_DMG_APP_PATH"]).resolve()
if application.name != "Thozha.app" or not application.is_dir():
    raise RuntimeError("Expected the signed Thozha.app bundle")

files = [str(application)]
symlinks = {"Applications": "/Applications"}
background = os.environ["THOZHA_DMG_BACKGROUND"]
format = "UDZO"
filesystem = "HFS+"

# A compact 900 x 600 point canvas backed by a 1800 x 1200 pixel asset.
window_rect = ((120, 120), (900, 600))
default_view = "icon-view"
show_status_bar = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_tab_view = False
show_icon_preview = True
show_item_info = False
arrange_by = None
icon_size = 144
text_size = 16
grid_spacing = 100
grid_offset = (0, 0)
scroll_position = (0, 0)
icon_locations = {
    "Thozha.app": (255, 315),
    "Applications": (645, 315),
}
