# Makes Finder show the DMG window as laid out: run on the mounted, read-write image's .DS_Store.
#   python finder-view.py /Volumes/VaultSpec\ Pass/.DS_Store
# dmgbuild records the view style ("icvl"). With it, Finder also applies your own "Group By" choice (Date Added,
# Kind…), which stacks the icons in groups over a plain background. Without it Finder keeps our picture and positions.
import sys

import ds_store

with ds_store.DSStore.open(sys.argv[1], "r+") as d:
    try:
        del d["."]["icvl"]
    except KeyError:
        pass
    window = d["."]["bwsp"]
    window.pop("PreviewPaneVisibility", None)
    d["."]["bwsp"] = window
