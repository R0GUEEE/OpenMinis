#!/bin/sh
# ============================================================================
# linuxkit — install, inspect and repair Shell Container images
# ============================================================================
#
#   deps/linuxkit/linuxkit.sh --root /tmp/profiles list
#   deps/linuxkit/linuxkit.sh --quiet verify all
#   deps/linuxkit/linuxkit.sh install <name> [--alpine v3.24|edge|latest]
#                                            [--url URL [--sha256 HEX]]
#                                            [--tarball FILE]
#   deps/linuxkit/linuxkit.sh import <name> <file.tar.gz> [--sha256 HEX]
#   deps/linuxkit/linuxkit.sh export <name> <out.tar.gz>
#   deps/linuxkit/linuxkit.sh verify <name> | all
#   deps/linuxkit/linuxkit.sh show <name>
#   deps/linuxkit/linuxkit.sh remove <name>
#   deps/linuxkit/linuxkit.sh prune
#
# Every command takes --root DIR when the images are somewhere else, and
# --quiet to keep only errors on stderr.
#
# What "verify" means here, because a fakefs is two things that can disagree:
# `data/` holds the bytes, `meta.db` holds what the kernel believes about
# them. A file on disk with no row is invisible to every guest program; a row
# with no file is a stat that succeeds and an open that fails. verify walks
# both and reports the mismatches instead of leaving the next person to guess
# why `ls` and the Finder disagree.
#
# This is the same pipeline the app runs (`LinuxKitInstaller`): fetch, check
# the digest, unpack with the guest importer, record what was installed. An
# image produced here boots in the app, and an image the app installed is
# listed, inspected and exported here.
# ============================================================================
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
IMPORTER="$ROOT/src/ios/Developer/LinuxKit/fakefs_import.py"
BUILD="$ROOT/deps/build"

# Container GuestARM64.xcconfig pins the guest architecture; a fakefs from any
# other arch mounts but cannot execute.
ARCH=${LINUXKIT_ARCH:-aarch64}

ROOTDIR=${LINUXKIT_ROOT:-}
QUIET=${LINUXKIT_QUIET:-0}
ALPINE_MIRROR=${LINUXKIT_ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}

say() { [ "$QUIET" = 1 ] || printf '%s\n' "$*"; }
warn() { printf 'linuxkit: %s\n' "$*" >&2; }
die() { printf 'linuxkit: %s\n' "$*" >&2; exit 1; }

usage() {
    sed -n '2,34p' "$0" | sed 's/^# \{0,1\}//'
}

valid_image_name() {
    case "$1" in
        ""|.|..|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;;
        *) [ "${#1}" -le 64 ] ;;
    esac
}

# ---------------------------------------------------------------------------
# Locations
# ---------------------------------------------------------------------------

# The image root: --root / LINUXKIT_ROOT, or the checkout's own sandbox.
default_root() {
    if [ -n "$ROOTDIR" ]; then printf '%s\n' "$ROOTDIR"; return; fi
    printf '%s\n' "$ROOT/deps/linuxkit/images"
}

image_exists() {
    root=$(default_root)
    for dir in "$root/linuxkit/$1" "$root/$1" "$root/alpine-rootfs"; do
        [ -f "$dir/meta.db" ] || continue
        case "$dir" in
            *"/alpine-rootfs") [ "$1" = "alpine-rootfs" ] || continue ;;
        esac
        printf '%s\n' "$dir"
        return 0
    done
    return 1
}

resolve_image() {
    valid_image_name "$1" || die "invalid image name '$1'"
    image_exists "$1" || die "no image named '$1' under $(default_root)/linuxkit"
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
    else die "no sha256sum or shasum on PATH"
    fi
}

need_sqlite() {
    command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 is required for this command"
}

fetch() {
    # Resumable: a dropped connection continues instead of restarting, which
    # for a 300 MB distribution image is the difference between "works on a
    # train" and "does not".
    url=$1; out=$2
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 --retry-delay 2 -C - -o "$out" "$url"
    else
        wget -c -O "$out" "$url"
    fi
}

# `SHA256SUMS` lines are "<digest>  <name>"; also accepts a bare digest.
checksum_for() {
    file=$1; sums=$2
    base=$(basename "$file")
    while read -r digest name; do
        [ "${#digest}" -eq 64 ] || continue
        if [ -z "${name:-}" ] || [ "$(basename "$name" | sed 's/^\*//')" = "$base" ]; then
            printf '%s\n' "$digest"
            return 0
        fi
    done < "$sums"
    return 1
}

# ---------------------------------------------------------------------------
# Fetching an Alpine minirootfs
# ---------------------------------------------------------------------------

# The mirror publishes branches as directories; take the highest vX.Y that
# actually has a minirootfs. v3.25 exists with no images, so presence must be
# probed rather than assumed.
alpine_branches() {
    url="$ALPINE_MIRROR/"
    html=$(curl -fsSL --max-time 30 "$url" 2>/dev/null) || return 1
    # Uppercase HREF is served by Apache's Alpine CDN index.
    # shellcheck disable=SC2018,SC2019
    printf '%s\n' "$html" | tr 'A-Z' 'a-z' | sed -n 's/.*href="\(v[0-9][0-9.]*\)\/\?".*/\1/p' \
        | sort -u -V -r
}

alpine_release_dir() {
    branch=$1
    printf '%s/%s/releases/%s/' "$ALPINE_MIRROR" "$branch" "$ARCH"
}

alpine_archive() {
    dir=$(alpine_release_dir "$1")
    html=$(curl -fsSL --max-time 30 "$dir") || return 1
    printf '%s\n' "$html" \
        | sed -n 's/.*href="\(alpine-minirootfs-[0-9][^"]*\.tar\.gz\)".*/\1/p' \
        | sort -V | tail -n 1
}

resolve_alpine() {
    # <spec> -> "<archive-url> <sha256>" on stdout
    spec=$1
    case "$spec" in
        latest|"")
            for branch in $(alpine_branches); do
                if resolved=$(resolve_alpine "$branch" 2>/dev/null); then
                    printf '%s\n' "$resolved"
                    return 0
                fi
            done
            return 1
            ;;
        [0-9]*) spec="v$spec" ;;
    esac
    dir=$(alpine_release_dir "$spec")
    archive=$(alpine_archive "$spec") || return 1
    [ -n "$archive" ] || return 1

    sums=$(curl -fsSL --max-time 30 "${dir}${archive}.sha256" 2>/dev/null \
        || curl -fsSL --max-time 30 "${dir}SHA256SUMS" 2>/dev/null) || return 1
    printf '%s\n' "$sums" > /tmp/linuxkit-sums.$$
    digest=$(checksum_for "$archive" /tmp/linuxkit-sums.$$) || { rm -f /tmp/linuxkit-sums.$$; return 1; }
    rm -f /tmp/linuxkit-sums.$$
    printf '%s %s\n' "${dir}${archive}" "$digest"
}

cmd_remote() {
    spec=${1:-latest}
    if line=$(resolve_alpine "$spec"); then
        url=$(printf '%s\n' "$line" | cut -d' ' -f1)
        digest=$(printf '%s\n' "$line" | cut -d' ' -f2)
        say "$(basename "$url")"
        say "  url    $url"
        say "  sha256 $digest"
    else
        die "no Alpine release found for '$spec' on $ALPINE_MIRROR"
    fi
}

# ---------------------------------------------------------------------------
# Unpacking
# ---------------------------------------------------------------------------

# The importer is stdlib-only Python, so it is the same code that runs in the
# app. Falling back to the C tool keeps this usable on a machine without
# python3 (at the cost of needing the built fakefsify).
unpack_into() {
    tarball=$1; dest=$2
    case "$tarball" in
        *.xz|*.txz|*.bz2|*.tbz|*.zst)
            # fakefsify only registers a gzip filter: everything else has to be
            # converted once, beside the archive.
            converted="${tarball%.*}.tar.gz"
            say "converting $(basename "$tarball") to .tar.gz"
            case "$tarball" in
                *.xz|*.txz) xz -dc "$tarball" | gzip -c > "$converted" ;;
                *.bz2|*.tbz) bzip2 -dc "$tarball" | gzip -c > "$converted" ;;
                *.zst) zstd -dc "$tarball" | gzip -c > "$converted" ;;
            esac
            tarball=$converted
            ;;
    esac

    if command -v python3 >/dev/null 2>&1 && [ -f "$IMPORTER" ]; then
        python3 "$IMPORTER" --tar "$tarball" --dest "$dest" --arch-tag "$ARCH" \
            --shared var/minis/attachments,var/minis/offloads,var/minis/workspace,var/minis/skills,var/minis/shared
        return $?
    fi

    [ -x "$BUILD/fakefsify" ] || die "neither python3 nor $BUILD/fakefsify is available; run deps/linuxkit/fakefsify-local.sh"
    mkdir -p "$dest"
    "$BUILD/fakefsify" "$tarball" "$dest"
    printf '%s\n' "$ARCH" > "$dest/.arch"
}

record() {
    # record <dir> <name> <distribution> <release> <origin> <source> <sha> <bytes>
    cat > "$1/linuxkit.json" <<EOF
{
  "schema" : 1,
  "name" : "$2",
  "distribution" : "$3",
  "release" : "$4",
  "origin" : "$5",
  "sourceURL" : "$6",
  "sha256" : "$7",
  "archiveBytes" : $8,
  "installedAt" : "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
EOF
}

cmd_install() {
    name=${1:-}; shift || true
    [ -n "$name" ] || die "install needs a name"
    valid_image_name "$name" || die "image names must start with a letter or number and use only letters, numbers, dots, hyphens or underscores"
    alpine=; url=; tarball=; expected=
    while [ $# -gt 0 ]; do
        case "$1" in
            --alpine) alpine=${2:-latest}; shift 2 ;;
            --url) url=${2:?}; shift 2 ;;
            --tarball) tarball=${2:?}; shift 2 ;;
            --sha256) expected=${2:?}; shift 2 ;;
            *) die "unknown option $1" ;;
        esac
    done
    [ -n "$alpine$url$tarball" ] || die "install needs --alpine, --url or --tarball"

    root=$(default_root)
    dest="$root/linuxkit/$name"
    [ -e "$dest" ] && die "$dest already exists; remove it first or pick another name"
    mkdir -p "$root/linuxkit"

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT

    if [ -n "$tarball" ]; then
        [ -f "$tarball" ] || die "no such file: $tarball"
        archive=$tarball
        distribution=$(basename "$tarball" | sed 's/-.*//')
        release=
        source=$tarball
    else
        if [ -n "$url" ]; then
            source=$url
            distribution=$(basename "$url" | sed 's/[-_].*//')
            release=
        else
            line=$(resolve_alpine "$alpine") || die "cannot resolve Alpine '$alpine'"
            source=$(printf '%s\n' "$line" | cut -d' ' -f1)
            expected=${expected:-$(printf '%s\n' "$line" | cut -d' ' -f2)}
            release=$(basename "$source" | sed 's/alpine-minirootfs-//; s/-[a-z0-9]*\.tar\.gz//')
            distribution="Alpine Linux"
        fi
        archive="$tmp/$(basename "$source")"
        say "downloading $(basename "$source")"
        fetch "$source" "$archive" >&2 || die "download failed: $source"
    fi

    actual=$(sha256_of "$archive")
    if [ -n "$expected" ]; then
        if [ "$actual" != "$expected" ]; then
            die "checksum mismatch: expected $expected, got $actual"
        fi
        say "checksum ok"
    else
        warn "no checksum supplied; recording $actual for reference"
    fi

    say "unpacking into $dest"
    if ! unpack_into "$archive" "$dest"; then
        rm -rf "$dest"
        die "import failed; removed the incomplete destination"
    fi

    bytes=$(wc -c < "$archive" | tr -d ' ')
    record "$dest" "$name" "${distribution:-imported}" "$release" download "$source" "$actual" "$bytes"

    cmd_verify "$name"
    say "installed $name"
}

cmd_import() {
    name=${1:-}; file=${2:-}
    [ -n "$name" ] || die "usage: import <name> <file.tar.gz> [--sha256 HEX]"
    valid_image_name "$name" || die "image names must start with a letter or number and use only letters, numbers, dots, hyphens or underscores"
    [ -n "$file" ] || die "usage: import <name> <file.tar.gz> [--sha256 HEX]"
    shift 2
    expected=
    while [ $# -gt 0 ]; do
        case "$1" in
            --sha256) expected=${2:?}; shift 2 ;;
            *) die "unknown option $1" ;;
        esac
    done
    [ -f "$file" ] || die "no such file: $file"

    root=$(default_root)
    dest="$root/linuxkit/$name"
    [ -e "$dest" ] && die "$dest already exists"
    mkdir -p "$root/linuxkit"

    actual=$(sha256_of "$file")
    [ -z "$expected" ] || [ "$actual" = "$expected" ] || die "checksum mismatch"

    if ! unpack_into "$file" "$dest"; then
        rm -rf "$dest"
        die "import failed; removed the incomplete destination"
    fi
    record "$dest" "$name" "imported" "" import "$file" "$actual" "$(wc -c < "$file" | tr -d ' ')"
    cmd_verify "$name"
    say "imported $name"
}

cmd_export() {
    name=$1; out=${2:-"$1.tar.gz"}
    dir=$(resolve_image "$name")
    need_sqlite
    if command -v python3 >/dev/null 2>&1; then
        python3 "$HERE/export_image.py" "$dir" "$out"
    else
        [ -x "$BUILD/unfakefsify" ] || die "python3 or deps/build/unfakefsify is required"
        rm -f "$out"
        "$BUILD/unfakefsify" "$dir" "$out"
    fi
}

cmd_list() {
    root=$(default_root)
    say "images under $root"
    found=0
    for dir in "$root/linuxkit"/* "$root/alpine-rootfs"; do
        if [ ! -f "$dir/meta.db" ] || [ ! -d "$dir/data" ]; then
            continue
        fi
        found=1
        name=$(basename "$dir")
        release=$(sed -n 's/.*"release" : "\(.*\)".*/\1/p' "$dir/linuxkit.json" 2>/dev/null || true)
        origin=$(sed -n 's/.*"origin" : "\(.*\)".*/\1/p' "$dir/linuxkit.json" 2>/dev/null || true)
        bytes=$(du -sk "$dir" 2>/dev/null | cut -f1)
        say "  $name  ${release:-?}  ${origin:-bundled}  $((bytes / 1024)) MB"
    done
    [ "$found" = 1 ] || say "  (none)"
}

cmd_show() {
    dir=$(resolve_image "$1")
    need_sqlite
    say "image     $dir"
    [ -f "$dir/linuxkit.json" ] && sed 's/^/  /' "$dir/linuxkit.json"
    say "arch      $(cat "$dir/.arch" 2>/dev/null || echo '(missing)')"
    rows=$(sqlite3 "$dir/meta.db" "select count(*) from paths")
    stats=$(sqlite3 "$dir/meta.db" "select count(*) from stats")
    say "paths     $rows"
    say "inodes    $stats"
    say "database  $(sqlite3 "$dir/meta.db" 'pragma integrity_check' | head -1)"
    if [ -f "$dir/data/etc/alpine-release" ]; then
        say "release   $(cat "$dir/data/etc/alpine-release")"
    fi
    if [ -f "$dir/data/etc/hostname" ]; then
        say "hostname  $(cat "$dir/data/etc/hostname")"
    fi
}

cmd_verify() {
    name=$1
    if [ "$name" = all ]; then
        root=$(default_root)
        status=0
        for dir in "$root/linuxkit"/* "$root/alpine-rootfs"; do
            [ -f "$dir/meta.db" ] || continue
            verify_one "$dir" || status=1
        done
        return $status
    fi
    verify_one "$(resolve_image "$name")"
}

verify_one() {
    dir=$1
    label=$(basename "$dir")
    need_sqlite
    status=0

    if [ ! -d "$dir/data" ]; then
        warn "$label: missing data/"; return 1
    fi
    if [ ! -f "$dir/meta.db" ]; then
        warn "$label: missing meta.db"; return 1
    fi

    tag=$(cat "$dir/.arch" 2>/dev/null || echo "")
    if [ "$tag" != "$ARCH" ]; then
        warn "$label: arch tag is '${tag:-missing}', expected $ARCH"
        status=1
    fi

    integrity=$(sqlite3 "$dir/meta.db" 'pragma integrity_check' 2>&1 | head -1)
    if [ "$integrity" != "ok" ]; then
        warn "$label: meta.db integrity: $integrity"
        status=1
    fi

    # Rows with no file on disk: stat succeeds, open fails.
    sqlite3 "$dir/meta.db" "select cast(path as text) from paths" > /tmp/linuxkit-paths.$$ 2>/dev/null || true
    missing=$(while IFS= read -r p; do
        [ -e "$dir/data$p" ] || [ -L "$dir/data$p" ] || printf '%s\n' "$p"
    done < /tmp/linuxkit-paths.$$ | head -20)

    # Files with no row: invisible to every guest program.
    orphans=$(cd "$dir/data" && find . -mindepth 1 | sed 's|^\.||' | awk 'NR==FNR { seen[$0]=1; next } !($0 in seen)' /tmp/linuxkit-paths.$$ - 2>/dev/null | head -20)
    rm -f /tmp/linuxkit-paths.$$

    if [ -n "$missing" ]; then
        warn "$label: rows with no file (guest sees them but cannot open):"
        printf '%s\n' "$missing" | sed 's/^/    /' >&2
        status=1
    fi
    if [ -n "$orphans" ]; then
        warn "$label: files with no row (invisible inside the container):"
        printf '%s\n' "$orphans" | sed 's/^/    /' >&2
        status=1
    fi

    if [ "$status" = 0 ]; then
        say "$label: ok"
    fi
    return $status
}

cmd_remove() {
    dir=$(resolve_image "$1")
    case "$dir" in
        */alpine-rootfs) die "refusing to remove the bundled image" ;;
    esac
    rm -rf "$dir"
    say "removed $(basename "$dir")"
}

cmd_prune() {
    root=$(default_root)
    for dir in "$root/linuxkit-staging"/*; do
        [ -d "$dir" ] || continue
        rm -rf "$dir"
        say "pruned $(basename "$dir")"
    done
}

while [ $# -gt 0 ]; do
    case "$1" in
        --root) ROOTDIR=${2:?}; shift 2 ;;
        --quiet) QUIET=1; shift ;;
        *) break ;;
    esac
done
command_name=${1:-help}
[ $# -gt 0 ] && shift

case "$command_name" in
    list|ls) cmd_list ;;
    remote) cmd_remote "$@" ;;
    install) cmd_install "$@" ;;
    import) cmd_import "$@" ;;
    export) cmd_export "$@" ;;
    show|info) cmd_show "$@" ;;
    verify|check) cmd_verify "$@" ;;
    remove|rm) cmd_remove "$@" ;;
    prune) cmd_prune ;;
    help|-h|--help) usage ;;
    *) usage; exit 1 ;;
esac
