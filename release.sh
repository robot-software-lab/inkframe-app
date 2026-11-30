#!/usr/bin/env bash
# InkFrame App Release Script
# Automatically updates pubspec.yaml & kInkFrameAppVersion, commits,
# tags v<VER> and pushes to GitHub to trigger Android APK + iOS IPA GitHub Release.
#
# Usage:
#   ./release.sh 0.6.2 "更新说明"
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "用法: ./release.sh <版本号, 如 0.6.2> [发布说明]" >&2
    exit 1
fi

VER="${1#v}"
TAG="v${VER}"
NOTES="${2:-InkFrame App ${TAG}}"
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

cd "$PROJECT_DIR"

python3 - "$VER" <<'PY'
import re, sys
from pathlib import Path

ver = sys.argv[1]

# 1. Bump pubspec.yaml version + build number
pub = Path("pubspec.yaml")
txt = pub.read_text(encoding="utf-8")
m = re.search(r"version:\s*[\d.]+\+(\d+)", txt)
next_build = (int(m.group(1)) + 1) if m else 1
if not re.search(rf"version:\s*{re.escape(ver)}\+\d+", txt):
    txt = re.sub(r"version:\s*[^\s]+", f"version: {ver}+{next_build}", txt, count=1)
    pub.write_text(txt, encoding="utf-8")

# 2. Sync kInkFrameAppVersion in release_service.dart
rs = Path("lib/services/release_service.dart")
rst = rs.read_text(encoding="utf-8")
rst = re.sub(r"kInkFrameAppVersion\s*=\s*'[^']+'", f"kInkFrameAppVersion = '{ver}'", rst, count=1)
rs.write_text(rst, encoding="utf-8")
PY

if [[ -n "$(git status --porcelain)" ]]; then
    git add pubspec.yaml lib/services/release_service.dart
    git commit -m "release: ${TAG} — ${NOTES}"
    git push origin main
fi

echo "[InkFrame App] Tagging ${TAG} and pushing to trigger APK + IPA GitHub Release..."
git tag -f -a "$TAG" -m "$NOTES"
git push origin "$TAG" --force
echo "Tag ${TAG} pushed! GitHub Actions will build & publish to public inkframe-releases:"
echo "  https://github.com/robot-software-lab/inkframe-releases/releases/tag/${TAG}"
