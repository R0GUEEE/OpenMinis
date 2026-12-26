#!/usr/bin/env bash
# Prebuilt native dependencies (LAME, FFmpeg, iSH, Alpine rootfs, rclone).
#
#   scripts/native-deps.sh key       print the key of the committed deps/ tree
#   scripts/native-deps.sh fetch     download and unpack the matching bundle
#   scripts/native-deps.sh build     build everything from source (macOS)
#   scripts/native-deps.sh pack      write build/native-deps/<bundle>.tar.gz
#   scripts/native-deps.sh publish   upload the packed bundle as a release (gh)
#
# The key hashes the committed deps/ tree (including the deps/ish submodule
# commit) and this script, so any change there selects a new bundle and a stale
# one is never picked up. fetch exits 3 when no bundle exists for the key:
# build from source then.
#
# NATIVE_DEPS_REPO=owner/name overrides the repository fetched from.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

KEY="$( { git ls-tree HEAD deps/; git ls-tree HEAD scripts/native-deps.sh; } \
  | git hash-object --stdin | cut -c1-16)"
TAG="native-deps-$KEY"
BUNDLE="$TAG.tar.gz"
DIST="$ROOT/build/native-deps"

# What the Xcode project reads. A bundle missing any of these is rejected.
REQUIRED=(
  deps/libs/libish.a deps/libs/libish_emu.a deps/libs/libfakefs.a deps/libs/libish_aot.a
  deps/include/ish/ish.h
  deps/resources/alpine-rootfs.zip deps/resources/RootfsPatch.bundle
  deps/frameworks/FFmpeg.framework/Headers
  deps/frameworks/FFmpeg.xcframework deps/frameworks/libavcodec.xcframework
  deps/frameworks/libavformat.xcframework deps/frameworks/libavutil.xcframework
  deps/frameworks/libavfilter.xcframework deps/frameworks/libswresample.xcframework
  deps/frameworks/libswscale.xcframework deps/frameworks/Rclone.xcframework
)

check_outputs() {
  local base="$1" f missing=0
  for f in "${REQUIRED[@]}"; do
    [ -e "$base/$f" ] || { echo "error: missing $f" >&2; missing=1; }
  done
  return "$missing"
}

require_clean() {
  [ -z "$(git status --porcelain --ignore-submodules=untracked -- deps scripts/native-deps.sh)" ] || {
    echo "error: deps/ or scripts/native-deps.sh has uncommitted changes, so key $KEY does not describe it" >&2
    exit 1
  }
}

sha256() { shasum -a 256 "$1" 2>/dev/null || sha256sum "$1"; }

repo() {
  local r="${NATIVE_DEPS_REPO:-${GITHUB_REPOSITORY:-}}"
  [ -n "$r" ] || r="$(git remote get-url origin | sed -E 's#^.*github\.com[:/]##; s#\.git$##')"
  echo "$r"
}

cmd_fetch() {
  require_clean
  local url tmp code
  url="${NATIVE_DEPS_URL:-https://github.com/$(repo)/releases/download}/$TAG"
  tmp="$(mktemp -d)"
  # Expanded now: tmp is local and gone by the time the trap runs.
  trap "rm -rf '$tmp'" EXIT
  code="$(curl -sL --retry 3 -o "$tmp/sum" -w '%{http_code}' "$url/$BUNDLE.sha256")" || code=000
  if [ "$code" != 200 ]; then
    echo "No prebuilt bundle for $TAG (HTTP $code)" >&2
    exit 3
  fi
  curl -fL --retry 3 -sS -o "$tmp/$BUNDLE" "$url/$BUNDLE"
  [ "$(cut -d' ' -f1 < "$tmp/sum")" = "$(sha256 "$tmp/$BUNDLE" | cut -d' ' -f1)" ] || {
    echo "error: checksum mismatch for $BUNDLE" >&2; exit 1; }
  mkdir "$tmp/x"
  tar xzf "$tmp/$BUNDLE" -C "$tmp/x"
  check_outputs "$tmp/x"
  local d
  for d in libs include resources frameworks; do
    rm -rf "deps/$d"
    mv "$tmp/x/deps/$d" "deps/$d"
  done
  echo "Installed $TAG"
}

cmd_build() {
  git submodule update --init --recursive
  # FFmpeg links against LAME, so the order matters.
  ./deps/build_lame.sh
  ./deps/build_ffmpeg.sh
  ./deps/build_ish.sh
  ./deps/prepare_alpine_rootfs.sh
  # Go 1.27 cannot compile rclone's pinned go-json-experiment dependency.
  GOTOOLCHAIN=go1.25.5 ./deps/build_rclone_ios.sh
  check_outputs "$ROOT"
}

cmd_pack() {
  require_clean
  check_outputs "$ROOT"
  mkdir -p "$DIST"
  # alpine-rootfs/ is the unpacked form of alpine-rootfs.zip; Xcode uses the zip.
  tar czf "$DIST/$BUNDLE" --exclude 'deps/resources/alpine-rootfs' \
    deps/libs deps/include deps/resources deps/frameworks
  (cd "$DIST" && sha256 "$BUNDLE" > "$BUNDLE.sha256")
  ls -lh "$DIST/$BUNDLE"
}

cmd_publish() {
  local r; r="$(repo)"
  if ! gh release view "$TAG" --repo "$r" >/dev/null 2>&1; then
    gh release create "$TAG" --repo "$r" --target "$(git rev-parse HEAD)" \
      --prerelease --latest=false --title "Native dependencies $KEY" \
      --notes "Prebuilt from deps/ at $(git rev-parse HEAD) by scripts/native-deps.sh. Build input, not an app release."
  fi
  # The checksum goes last: fetch treats it as the sign of a complete upload.
  gh release upload "$TAG" "$DIST/$BUNDLE" --repo "$r" --clobber
  gh release upload "$TAG" "$DIST/$BUNDLE.sha256" --repo "$r" --clobber
}

case "${1:-}" in
  key) echo "$KEY" ;;
  fetch) cmd_fetch ;;
  build) cmd_build ;;
  pack) cmd_pack ;;
  publish) cmd_publish ;;
  *) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
