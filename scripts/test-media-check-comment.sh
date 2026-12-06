#!/usr/bin/env bash
# Smoke-test media-check findings JSON + sticky PR comment markdown.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "1) live check against HEAD writes findings + comment"
ruby scripts/media-check.rb --ref HEAD \
  --findings-json "$TMP/live.json" \
  --comment-md "$TMP/live.md" \
  >"$TMP/live.txt"

python3 - <<'PY' "$TMP/live.json" "$TMP/live.md" "$TMP/live.txt"
import json, sys
from pathlib import Path
jpath, mpath, tpath = map(Path, sys.argv[1:])
report = json.loads(jpath.read_text())
md = mpath.read_text()
text = tpath.read_text()
assert "stale" in report and "assets" in report and "total" in report
assert "<!-- topkit-media-check -->" in md
assert "Media check" in md
if report["stale"]:
    assert report["stale_count"] == len(report["assets"]) > 0
    assert "may be out of date" in md
    assert "does not block merge" in md
    assert "may be out of date" in text
else:
    assert report["stale_count"] == 0 and report["assets"] == []
    assert "all assets match" in md
    assert "all" in text and "match" in text
print(f"   live: stale={report['stale']} count={report['stale_count']}/{report['total']}")
PY

echo "2) fake stale manifest forces a sticky-comment body"
FAKE_MANIFEST="$TMP/manifest.yaml"
cat >"$FAKE_MANIFEST" <<'YAML'
version: 1
assets:
  - id: fake-asset
    kind: screenshot
    made: test
    made_from: HEAD~1
    files:
      - path: docs/gifs/1.gif
        used_in: README GIF 1
    text:
      - "___media_check_missing_string_xyz___"
    sources:
      - Topkit/AppDelegate.swift
YAML

ruby scripts/media-check.rb --ref HEAD --manifest "$FAKE_MANIFEST" \
  --findings-json "$TMP/fake.json" \
  --comment-md "$TMP/fake.md" \
  >"$TMP/fake.txt"

python3 - <<'PY' "$TMP/fake.json" "$TMP/fake.md"
import json, sys
from pathlib import Path
report = json.loads(Path(sys.argv[1]).read_text())
md = Path(sys.argv[2]).read_text()
assert report["stale"] is True
assert report["stale_count"] >= 1
assert any(a["id"] == "fake-asset" for a in report["assets"])
assert "<!-- topkit-media-check -->" in md
assert "**Media check**" in md
assert "does not block merge" in md
assert "`fake-asset`" in md
assert "text gone" in md or "source changed" in md
assert "media/build.rb" in md
print("   fake stale manifest: comment shape OK")
PY

echo "3) empty manifest: clean comment (CI should delete sticky comment)"
EMPTY="$TMP/empty.yaml"
cat >"$EMPTY" <<'YAML'
version: 1
assets: []
YAML
ruby scripts/media-check.rb --ref HEAD --manifest "$EMPTY" \
  --findings-json "$TMP/empty.json" \
  --comment-md "$TMP/empty.md" \
  >"$TMP/empty.txt"
python3 - <<'PY' "$TMP/empty.json" "$TMP/empty.md"
import json, sys
from pathlib import Path
report = json.loads(Path(sys.argv[1]).read_text())
md = Path(sys.argv[2]).read_text()
assert report["stale"] is False
assert report["assets"] == []
assert "all assets match" in md
assert "<!-- topkit-media-check -->" in md
print("   empty manifest: clean comment OK")
PY

echo "4) Actions annotation + sticky-comment helpers exist"
python3 - <<'PY'
from pathlib import Path
src = Path("scripts/media-check.rb").read_text()
assert "sync_github_pr_comment" in src
assert "emit_actions_annotation" in src
assert "::warning title=Media check::" in src
assert "COMMENT_MARKER" in src
assert "does not block merge" in src
print("   media-check.rb: Actions sticky comment + warning OK")
PY

echo "5) GITHUB_ACTIONS warning line is emitted when stale"
GITHUB_ACTIONS=true ruby scripts/media-check.rb --ref HEAD --manifest "$FAKE_MANIFEST" \
  >"$TMP/actions.txt"
python3 - <<'PY' "$TMP/actions.txt"
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
assert "::warning title=Media check::" in text
assert "does not block merge" in text
print("   Actions warning annotation OK")
PY

echo "OK: media-check comment outputs look right."
