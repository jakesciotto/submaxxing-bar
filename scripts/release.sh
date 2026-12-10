#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -n 's/.*static let version = "\(.*\)"/\1/p' Sources/SubmaxxingBar/AppInfo.swift)

if [[ "${1:-}" == "publish" ]]; then
  [[ -z "$(git status --porcelain)" ]] || { echo "commit your changes first, so the release matches main." >&2; exit 1; }
  git fetch -q --tags origin main
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "push main first." >&2; exit 1; }
  if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
    echo "v$VERSION exists. bump AppInfo.version first." >&2
    exit 1
  fi
  swift test || { echo "tests failed. fix them before you tag v$VERSION." >&2; exit 1; }
  git tag -a "v$VERSION" -m "v$VERSION"
  git push origin "v$VERSION"
  echo "pushed v$VERSION. github actions builds, attests and drafts the release."
  echo "next: gh run watch, then gh release edit v$VERSION --draft=false"
  exit 0
fi

UNIVERSAL=1 ./scripts/build-app.sh
mkdir -p dist
ditto -c -k --keepParent "build/Submaxxing Bar.app" dist/SubmaxxingBar.zip
echo "packaged: $PWD/dist/SubmaxxingBar.zip (local test build, not for release)"
