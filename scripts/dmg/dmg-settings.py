# dmgbuild settings for the VaultSpec Pass DMG. Used by scripts/release-mac.sh:
#   dmgbuild -s scripts/dmg/dmg-settings.py -D app=<VaultSpec Pass.app> -D background=<background.tiff> "VaultSpec Pass" out.dmg
# The background is drawn by render-background.swift; icon positions here must match it.
app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)

# Read-write: release-mac.sh fixes the Finder view (finder-view.py), then compresses it.
format = "UDSB"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
hide_extensions = ["VaultSpec Pass.app"]

background = defines["background"]  # noqa: F821
# 420 points of picture plus the title bar.
window_rect = ((200, 160), (660, 452))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 112
text_size = 13
arrange_by = None
icon_locations = {
    "VaultSpec Pass.app": (170, 236),
    "Applications": (490, 236),
}
