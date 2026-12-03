#!/usr/bin/env python3
"""Turn a Reframed project (.frm) into an edit file for compose.py.

Tommy's original videos live as Reframed projects in ~/Reframed (1.frm, 2.frm,
3.frm). Reading them gives the exact cuts, zooms and pointer settings he chose,
which media/reference/*.edit.json keeps as the style reference, and lets
compose.py be checked against the real exports.

Usage: reframed_edit.py ~/Reframed/3.frm OUT.edit.json
"""

from __future__ import annotations

import json
import sys
from pathlib import Path


def convert(frm: Path) -> dict:
    p = json.loads((frm / "project.json").read_text())
    es = p["editorState"]
    cs = es["cursorSettings"]
    col = cs.get("clickHighlightColor", {"r": 0, "g": 0, "b": 0})
    clips = []
    for tr in es["importedVideoTracks"]:
        for r in tr["regions"]:
            clips.append({
                "name": tr["name"],
                "src": str(frm / tr["relativePath"]),
                "pointer": str(frm / tr["cursorMetadataRelativePath"]) if tr.get("cursorMetadataRelativePath") else None,
                "start": round(r["startSeconds"], 4),
                "end": round(r["endSeconds"], 4),
                "src_in": round(r["sourceInSeconds"], 4),
            })
    clips.sort(key=lambda c: c["start"])
    z = es["zoomSettings"]
    return {
        "from": str(frm),
        "fps": p["fps"],
        "size": [p["screenSize"]["width"], p["screenSize"]["height"]],
        "duration": round(es["trimEndSeconds"] - es["trimStartSeconds"], 4),
        "cursor": {
            "show": cs["showCursor"],
            "size": cs["cursorSize"],
            "show_clicks": cs["showClickHighlights"],
            "click_size": cs["clickHighlightSize"],
            "click_color": [round(col["r"] * 255), round(col["g"] * 255), round(col["b"] * 255)],
        },
        "zoom": {
            "follow_default": z.get("zoomFollowCursor", False) and z.get("zoomEnabled", True),
            "keyframes": [
                {"t": round(k["t"], 4), "level": k["zoomLevel"], "cx": round(k["centerX"], 4),
                 "cy": round(k["centerY"], 4), "follow": k.get("followCursor")}
                for k in z["keyframes"]
            ] if z.get("zoomEnabled", True) else [],
        },
        "clips": clips,
    }


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    edit = convert(Path(sys.argv[1]).expanduser())
    Path(sys.argv[2]).write_text(json.dumps(edit, indent=1) + "\n")
    print(f"{sys.argv[2]}: {len(edit['clips'])} clips, {len(edit['zoom']['keyframes'])} zoom keys, {edit['duration']}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
