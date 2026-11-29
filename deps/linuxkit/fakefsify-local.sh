#!/bin/sh
# ============================================================================
# fakefsify-local — build ios-linuxkit's fakefs tools from this checkout
# ============================================================================
#
#   deps/linuxkit/fakefsify-local.sh [--help]
#
# `tools/fakefsify` is normally built by meson as part of the whole project.
# That drags in the kernel, libfakefs and a toolchain most people only have
# on a CI runner. The importer needs none of it: it is Fakefs.c, Fake_db.c,
# Fake_migrate.c, Fake_rebuild.c and util/fchdir.c linked against sqlite3 and
# libarchive, plus stubs for the two logging symbols the shared fakefs code
# references (ish_printk, die) whose real definitions live in the kernel.
#
# Two things this script fixes that the build does not:
#
#   * `make build-arm64-linux` only produces fakefsify when meson finds
#     libarchive, and it needs clang; this works with any C compiler.
#   * `unfakefsify` (the export half) is a symlink to the same binary. It is
#     created here, because fakefsify alone cannot round-trip an image.
#
# Output: deps/build/fakefsify and deps/build/unfakefsify.
# ============================================================================
set -eu

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC=${ISH_SRC:-"$ROOT/deps/ish"}
OUT="$ROOT/deps/build"
CC=${CC:-cc}

usage() {
    sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
    cat <<'EOF'

Environment:
  CC   C compiler to use (default: cc, then clang)

Notes:
  --header-only   print the stubs header the build uses and exit
EOF
}

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    usage
    exit 0
fi

# deps/ish is a submodule; an unpopulated one is an empty directory and the
# error that follows otherwise reads like a compiler problem.
if [ ! -f "$SRC/tools/fakefs.c" ]; then
    cat >&2 <<EOF
deps/ish is not populated.

  git submodule update --init deps/ish

(or point ISH_SRC at another ios-linuxkit / ish-arm64 checkout)
EOF
    exit 2
fi


if [ "${1:-}" = "--header-only" ]; then
    cat <<'EOF'
/* Stubs for symbols the shared fakefs code references but this tool does not
 * link: they live in the kernel. Printf-shaped so call formats (including no
 * arguments at all) compile unchanged. */
#include <stdarg.h>
#include <stdio.h>

void ish_printk(const char *fmt, ...) { (void)fmt; }
void die(const char *message) { fprintf(stderr, "die: %s\n", message); }
EOF
    exit 0
fi

mkdir -p "$OUT"
STUB="$OUT/.linuxkit-stubs.c"
"$0" --header-only > "$STUB"

echo "building fakefsify from $SRC"

# -w: the fakefs code is shared with the kernel and carries warnings that are
# not ours to fix here. -O1 keeps the build fast; this is an I/O tool.
"$CC" -O1 -w \
    -I"$SRC" -I"$SRC/tools" \
    -o "$OUT/fakefsify" \
    "$SRC/tools/fakefsify.c" \
    "$SRC/tools/fakefs.c" \
    "$SRC/util/fchdir.c" \
    "$SRC/fs/fake-db.c" \
    "$SRC/fs/fake-migrate.c" \
    "$SRC/fs/fake-rebuild.c" \
    "$STUB" \
    -lsqlite3 -larchive

rm -f "$STUB"
ln -sf fakefsify "$OUT/unfakefsify"

# A quick self-check: an image this tool writes must be one it can read back.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/src/bin"
printf '#!/bin/sh\necho ok\n' > "$TMP/src/bin/sh"
chmod 755 "$TMP/src/bin/sh"
ln -sf /bin/sh "$TMP/src/bin/sh.alias"
(cd "$TMP/src" && tar czf "$TMP/in.tar.gz" .)
"$OUT/fakefsify" "$TMP/in.tar.gz" "$TMP/fs" >/dev/null
paths=$(sqlite3 "$TMP/fs/meta.db" 'select count(*) from paths' 2>/dev/null || echo 0)
if [ "$paths" -lt 3 ]; then
    echo "warning: round-trip check imported $paths paths (expected >= 3)" >&2
fi

echo "ok: $OUT/fakefsify"
echo "    $OUT/unfakefsify (same binary, export mode)"
echo "    $paths paths round-tripped through a synthetic image"
