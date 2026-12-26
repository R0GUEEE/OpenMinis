#!/usr/bin/env bash
# Build the OpenMinis IPA on Linux (or WSL2). No Mac, no Xcode install.
#
#   scripts/build-ipa-linux.sh --check          what is missing on this machine?
#   scripts/build-ipa-linux.sh                  full build -> build/OpenMinis-unsigned.ipa
#
# Options:
#   --check          only report missing tools, then exit
#   --deps-only      build the native libraries and stop
#   --rebuild-deps   ignore native libraries built by an earlier run
#   --debug          Debug configuration (default: Release)
#
# How it works:
#   * xcross (https://github.com/arxdeus/xcross) compiles Minis.xcodeproj with
#     the swift.org toolchain, using an iOS SDK extracted from Xcode.xip.
#   * The scripts in deps/ call xcrun, xcodebuild, codesign, libtool, ... which
#     only exist on macOS. This script puts small LLVM-based stand-ins first on
#     PATH, so those scripts run unmodified.
#   * xcross does not run Xcode "Run Script" phases, so the two phases that
#     generate Swift sources are reproduced here.
#
# Environment:
#   IOS_SDK    path to iPhoneOS.sdk (default: the one xcross installed)
#   LLVM_BIN   directory with clang and ld64.lld (default: newest /usr/lib/llvm-*)
set -euo pipefail

ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
DEPS="$ROOT/deps"
OUT="$ROOT/build"
TC="$OUT/linux-toolchain"
SHIM="$TC/bin"
PROJECT="$ROOT/src/ios/Minis.xcodeproj"
CONFIG=release CHECK=0 DEPS_ONLY=0 REBUILD=0

for arg in "$@"; do
  case "$arg" in
    --check) CHECK=1 ;;
    --deps-only) DEPS_ONLY=1 ;;
    --rebuild-deps) REBUILD=1 ;;
    --debug) CONFIG=debug ;;
    -h|--help) sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg (try --help)" >&2; exit 2 ;;
  esac
done

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# ── Locate LLVM and the SDK ────────────────────────────────────────────────
if [ -z "${LLVM_BIN:-}" ]; then
  for d in $(ls -d /usr/lib/llvm-*/bin 2>/dev/null | sort -Vr) /usr/bin; do
    if [ -x "$d/clang" ] && [ -x "$d/ld64.lld" ]; then LLVM_BIN="$d"; break; fi
  done
fi
LLVM_BIN="${LLVM_BIN:-}"

SDK_BUNDLE="${XDG_CONFIG_HOME:-$HOME/.config}/xcross/swift-sdks/xcross-darwin.artifactbundle"
if [ -z "${IOS_SDK:-}" ]; then
  for d in "$SDK_BUNDLE"/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk; do
    [ -d "$d" ] && IOS_SDK="$d" && break
  done
fi
IOS_SDK="${IOS_SDK:-}"

# ── Prerequisites ──────────────────────────────────────────────────────────
missing=0
need() { # need <description> <how to get it> <test command...>
  local what="$1" how="$2"; shift 2
  if "$@" >/dev/null 2>&1; then printf '  ok       %s\n' "$what"
  else printf '  MISSING  %-34s %s\n' "$what" "$how"; missing=1; fi
}
llvm_ok()  { [ -n "$LLVM_BIN" ] && [ "$("$LLVM_BIN/clang" -dumpversion | cut -d. -f1)" -ge "${MIN_CLANG:-20}" ]; }
swift_ok() { local v; v="$(swift --version 2>&1 | sed -n 's/.*Swift version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | head -1)"
             set -- $v; [ "${1:-0}" -gt 6 ] || { [ "${1:-0}" -eq 6 ] && [ "${2:-0}" -ge 4 ]; }; }
llvm_tools() { local t; for t in ar nm ranlib strip otool lipo install-name-tool libtool-darwin; do
                 [ -x "$LLVM_BIN/llvm-$t" ] || return 1; done; }

step "Checking prerequisites"
need "build tools"        "apt install build-essential ninja-build meson pkg-config zip unzip curl patch file" \
     bash -c 'for t in make gcc ninja meson pkg-config zip unzip curl patch file python3 git; do command -v $t || exit 1; done'
need "libarchive headers" "apt install libarchive-dev"  pkg-config --exists libarchive
need "sqlite3 headers"    "apt install libsqlite3-dev"  bash -c 'echo "#include <sqlite3.h>" | gcc -E -'
need "Go"                 "https://go.dev/dl (1.21 or newer)" go version
need "clang + ld64.lld 20 or newer" "xcross setup"      llvm_ok
need "LLVM binary tools"  "apt install llvm-NN (same version as clang)" llvm_tools
if [ "$DEPS_ONLY" = 0 ]; then
  need "Swift 6.4 or newer" "https://www.swift.org/install/linux/" swift_ok
  need "xcross"             "https://github.com/arxdeus/xcross#installation" command -v xcross
fi
need "iOS SDK"            "xcross sdk install ~/Downloads/Xcode.xip" test -d "$IOS_SDK/usr/lib"
[ "$missing" = 0 ] || die "install the items marked MISSING, then run this again"
[ "$CHECK" = 0 ] || { echo; echo "Everything is in place."; exit 0; }

# ── macOS tool stand-ins ───────────────────────────────────────────────────
step "Preparing the Linux toolchain (SDK: $(basename "$IOS_SDK"), $("$LLVM_BIN/clang" --version | head -1))"
rm -rf "$TC"; mkdir -p "$SHIM"
export IOS_SDK LLVM_BIN MINIS_SHIM="$SHIM" MINIS_COMPAT="$TC/libcompat.a"

for t in ar nm ranlib strip otool lipo; do ln -s "$LLVM_BIN/llvm-$t" "$SHIM/$t"; done
ln -s "$LLVM_BIN/llvm-install-name-tool" "$SHIM/install_name_tool"
ln -s "$LLVM_BIN/llvm-libtool-darwin" "$SHIM/libtool"

# clang: turns Apple driver flags into a target triple. Anything without
# -arch arm64 (the Linux guest VDSO, host tools) goes straight through.
cat > "$SHIM/clang" <<'EOF'
#!/usr/bin/env bash
apple=0 link=1 sysroot=0 dylib=0 target=arm64-apple-ios14.0
args=()
while [ $# -gt 0 ]; do
  case "$1" in
    -arch) [ "$2" = arm64 ] || { echo "clang shim: unsupported -arch $2" >&2; exit 1; }
           apple=1; shift 2; continue ;;
    -miphoneos-version-min=*) apple=1; target="arm64-apple-ios${1#*=}"; shift; continue ;;
    -mios-simulator-version-min=*) apple=1; target="arm64-apple-ios${1#*=}-simulator"; shift; continue ;;
    -fembed-bitcode*) shift; continue ;;   # removed by Apple in Xcode 14
    -c|-S|-E|-M|-MM|-fsyntax-only|--version|-v|-dump*|-print*) link=0 ;;
    -isysroot) sysroot=1 ;;
    -dynamiclib|-shared) dylib=1 ;;
  esac
  args+=("$1"); shift
done
if [ $apple = 1 ]; then
  pre=(-target "$target")
  [ $sysroot = 1 ] || pre+=(-isysroot "$IOS_SDK")
  if [ $link = 1 ]; then
    # headerpad: install_name_tool later writes longer @rpath names.
    pre+=(-fuse-ld=lld -Wl,-headerpad,0x1000)
    [ ! -f "$MINIS_COMPAT" ] || args+=("$MINIS_COMPAT")
  fi
  args=("${pre[@]}" "${args[@]}")
fi
exec "$LLVM_BIN/clang" "${args[@]}"
EOF

cat > "$SHIM/xcrun" <<'EOF'
#!/usr/bin/env bash
sdk=iphoneos
while [ $# -gt 0 ]; do
  case "$1" in
    --sdk|-sdk) sdk="$2"; shift 2 ;;
    --show-sdk-path|-show-sdk-path)
      [ "$sdk" = iphoneos ] || { echo "xcrun shim: no $sdk SDK here" >&2; exit 1; }
      echo "$IOS_SDK"; exit 0 ;;
    -f|--find|-find)
      [ -x "$MINIS_SHIM/$2" ] || { echo "xcrun shim: no tool $2" >&2; exit 1; }
      echo "$MINIS_SHIM/$2"; exit 0 ;;
    *) break ;;
  esac
done
tool="${1:?xcrun shim: no tool given}"; shift
[ -x "$MINIS_SHIM/$tool" ] || { echo "xcrun shim: no tool $tool" >&2; exit 72; }
exec "$MINIS_SHIM/$tool" "$@"
EOF

# xcodebuild: only -create-xcframework, which is all deps/ uses.
cat > "$SHIM/xcodebuild" <<'EOF'
#!/usr/bin/env python3
import os, plistlib, shutil, sys
argv = sys.argv[1:]
if "-create-xcframework" not in argv:
    sys.exit("xcodebuild shim: only -create-xcframework is supported")
argv.remove("-create-xcframework")
slices, out = [], None
while argv:
    flag, value = argv.pop(0), argv.pop(0)
    if flag == "-output": out = value
    elif flag in ("-framework", "-library"): slices.append([value, None])
    elif flag == "-headers": slices[-1][1] = value
    else: sys.exit(f"xcodebuild shim: unknown option {flag}")
libs = []
for path, headers in slices:
    path = path.rstrip("/")
    sim = "simulator" in path
    ident = "ios-arm64" + ("-simulator" if sim else "")
    dest = os.path.join(out, ident)
    os.makedirs(dest)
    name = os.path.basename(path)
    entry = {"LibraryIdentifier": ident, "LibraryPath": name,
             "SupportedArchitectures": ["arm64"], "SupportedPlatform": "ios"}
    if sim: entry["SupportedPlatformVariant"] = "simulator"
    if os.path.isdir(path):
        shutil.copytree(path, os.path.join(dest, name), symlinks=True)
        entry["BinaryPath"] = f"{name}/{os.path.splitext(name)[0]}"
    else:
        shutil.copy2(path, dest)
        entry["BinaryPath"] = name
    if headers:
        shutil.copytree(headers, os.path.join(dest, "Headers"))
        entry["HeadersPath"] = "Headers"
    libs.append(entry)
with open(os.path.join(out, "Info.plist"), "wb") as f:
    plistlib.dump({"AvailableLibraries": libs, "CFBundlePackageType": "XFWK",
                   "XCFrameworkFormatVersion": "1.0"}, f)
EOF

# sed: BSD spells in-place editing "sed -i '' ...", which GNU sed rejects.
cat > "$SHIM/sed" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = -i ] && [ $# -gt 1 ] && [ -z "$2" ]; then shift 2; set -- -i "$@"; fi
exec /usr/bin/env -S PATH=/usr/bin:/bin sed "$@"
EOF

# Frameworks are signed together with the app, so signing here is pointless.
printf '#!/bin/sh\nexit 0\n' > "$SHIM/codesign"
printf '#!/bin/sh\necho "%s"\n' "$IOS_SDK" > "$SHIM/xcode-select"
printf '#!/bin/sh\n[ "$*" = "-n hw.ncpu" ] && exec nproc\nexec /sbin/sysctl "$@"\n' > "$SHIM/sysctl"
chmod +x "$SHIM"/{clang,sed,xcrun,xcodebuild,codesign,xcode-select,sysctl}

# Linux clang ships no iOS compiler-rt, which normally provides the helper
# behind __builtin_available(). Same check, resolved from libSystem at runtime.
cat > "$TC/compat.c" <<'EOF'
typedef unsigned int u32;
typedef struct { u32 platform, version; } build_version;
extern void *dlsym(void *, const char *);
__attribute__((visibility("hidden")))
int __isPlatformVersionAtLeast(u32 platform, u32 major, u32 minor, u32 sub) {
    _Bool (*check)(u32, build_version *) =
        (_Bool (*)(u32, build_version *))dlsym((void *)-2, "_availability_version_check");
    build_version v = { platform, (major << 16) | ((minor & 0xff) << 8) | (sub & 0xff) };
    return check ? check(1, &v) : 0;
}
EOF
"$SHIM/clang" -arch arm64 -miphoneos-version-min=14.0 -Os -fno-builtin -c "$TC/compat.c" -o "$TC/compat.o"
"$SHIM/ar" rcs "$MINIS_COMPAT" "$TC/compat.o"

with_shims() { PATH="$SHIM:$PATH" "$@"; }

# ── Native dependencies ────────────────────────────────────────────────────
if [ "$REBUILD" = 1 ]; then
  rm -rf "$DEPS"/{lame-build,frameworks,libs,include,resources,build/rclone} \
         "$DEPS"/ish/{build-ios,build-native} "$DEPS/ffmpeg-6.1.2/build-ios"
fi

if [ ! -e "$DEPS/ish/meson.build" ]; then
  step "Fetching the iSH submodule"
  git -C "$ROOT" submodule update --init deps/ish
fi

if [ ! -f "$DEPS/lame-build/lib/libmp3lame.a" ]; then
  step "LAME"
  # The repository tracks stale macOS-built .o files; make must not reuse them.
  find "$DEPS/lame-3.100" -name '*.c' -exec touch {} +
  with_shims "$DEPS/build_lame.sh"
fi

if [ ! -d "$DEPS/frameworks/FFmpeg.xcframework" ]; then
  step "FFmpeg"
  with_shims "$DEPS/build_ffmpeg.sh"
fi

if [ ! -f "$DEPS/libs/libish_aot.a" ]; then
  step "iSH"
  with_shims "$DEPS/build_ish.sh"
  [ -s "$DEPS/resources/libvdso.so.elf" ] || die "iSH's VDSO was not built (is ld.lld installed?)"
fi

if [ ! -f "$DEPS/resources/alpine-rootfs.zip" ]; then
  step "Alpine root filesystem"
  # fakefsify runs on this machine. iSH has no arm64-guest gadgets for x86
  # hosts, so there it is configured for the x86 guest; fakefsify only writes
  # files and a database, which do not depend on the guest.
  guest=arm64; [ "$(uname -m)" = x86_64 ] && guest=x86
  ( cd "$DEPS/ish"
    [ -f build-native/build.ninja ] ||
      CC=clang PATH="$LLVM_BIN:$PATH" meson setup build-native --buildtype=release \
        -Dlog= -Dkernel=ish -Dengine=asbestos -Dguest_arch=$guest
    PATH="$LLVM_BIN:$PATH" ninja -C build-native tools/fakefsify )
  # Its own prerequisite check only knows Homebrew paths; ours already passed.
  sed -e "s|^SCRIPT_DIR=.*|SCRIPT_DIR='$DEPS'|" -e 's/^    check_prerequisites$/    :/' \
    "$DEPS/prepare_alpine_rootfs.sh" > "$TC/prepare_alpine_rootfs.sh"
  bash "$TC/prepare_alpine_rootfs.sh"
fi

if [ ! -d "$DEPS/frameworks/Rclone.xcframework" ]; then
  step "rclone"
  # Same as deps/build_rclone_ios.sh, device slice only. Go is pinned because
  # newer releases cannot compile rclone's go-json-experiment dependency.
  b="$DEPS/build/rclone/device"; mkdir -p "$b/include" "$DEPS/frameworks"
  ( cd "$DEPS/rclone-mobile"
    export PATH="$SHIM:$PATH" GOTOOLCHAIN=go1.25.5 CGO_ENABLED=1 GOOS=ios GOARCH=arm64
    export CC="$SHIM/clang -isysroot $IOS_SDK -miphoneos-version-min=16.0 -arch arm64"
    go build -buildmode=c-archive -trimpath -ldflags="-s -w" \
      -tags "${GO_TAGS-ts_omit_logtail,ts_omit_portmapper}" -o "$b/librclone.a" ./librclone )
  mv "$b/librclone.h" "$b/include/"
  with_shims xcodebuild -create-xcframework -library "$b/librclone.a" -headers "$b/include" \
    -output "$DEPS/frameworks/Rclone.xcframework"
fi

# ── Generated sources (Xcode "Run Script" phases) ──────────────────────────
step "Generated sources"
XCC="$ROOT/src/ios/Configs/ProviderCustomization.xcconfig"
[ -f "$XCC" ] || cp "$XCC.example" "$XCC"
mkdir -p "$ROOT/src/ios/Generated"
python3 - "$XCC" "$ROOT/src/ios/Generated/ProviderCustomizationGenerated.swift" <<'EOF'
import re, sys
value = ""
for line in open(sys.argv[1], encoding="utf-8"):
    m = re.match(r"\s*ANTHROPIC_OAUTH_IDENTIFIER_PROMPT\s*=(.*)", line)
    if m: value = m.group(1).split("//")[0].strip()
value = value.replace("\\", "\\\\").replace('"', '\\"')
open(sys.argv[2], "w", encoding="utf-8").write(
    "// Generated at build time. DO NOT EDIT, DO NOT COMMIT.\n"
    "enum ProviderCustomizationGenerated {\n"
    f'    static let anthropicOAuthIdentifierPrompt = "{value}"\n}}\n')
EOF
if [ "$CONFIG" = debug ]; then
  SRCROOT="$ROOT/src/ios" bash "$ROOT/scripts/gen_debug_skill.sh"
else
  echo '// Release build: the debug server is compiled out.' > "$ROOT/src/ios/Generated/DebugSkillGenerated.swift"
fi

[ "$DEPS_ONLY" = 0 ] || { step "Native dependencies are ready"; exit 0; }

# ── App ────────────────────────────────────────────────────────────────────
step "Building Minis ($CONFIG)"
stamp="$TC/started"; touch "$stamp"
( cd "$ROOT" && xcross swift build --project "$PROJECT" --scheme Minis --configuration "$CONFIG" --ipa )
ipa="$(find "$ROOT" -path '*/xcross-ios/*.ipa' -newer "$stamp" -print -quit)"
[ -n "$ipa" ] || die "xcross finished but produced no .ipa"
cp "$ipa" "$OUT/OpenMinis-unsigned.ipa"

# A skipped resource only warns during the build, so look inside the result.
step "Checking the IPA"
python3 - "$OUT/OpenMinis-unsigned.ipa" <<'EOF'
import plistlib, re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); names = z.namelist()
app = next(m.group(0) for n in names if (m := re.match(r"Payload/[^/]+\.app/", n)))
info = plistlib.loads(z.read(app + "Info.plist"))
want = [info["CFBundleExecutable"], "Assets.car", "alpine-rootfs.zip", "RootfsPatch.bundle/"]
want += [f"Frameworks/{f}.framework/{f}" for f in
         ("FFmpeg", "libavcodec", "libavformat", "libavutil", "libavfilter", "libswresample", "libswscale")]
want += [f"PlugIns/{p}.appex/" for p in ("MinisShare", "AgentWidgetExtension", "MinisFileProvider")]
missing = [w for w in want if not any(n.startswith(app + w) for n in names)]
if z.read(app + info["CFBundleExecutable"])[:8] != bytes.fromhex("cffaedfe0c000001"):
    missing.append("an arm64 main executable")
print(f'{info["CFBundleIdentifier"]} {info.get("CFBundleShortVersionString")}, iOS {info.get("MinimumOSVersion")}+')
if missing: sys.exit("error: the IPA is missing: " + ", ".join(missing))
EOF
ls -lh "$OUT/OpenMinis-unsigned.ipa"
