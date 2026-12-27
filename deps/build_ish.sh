#!/bin/bash
set -e

# ============================================================================
# AOK-Workstation Build Script for iOS Static Library
# ============================================================================
# Builds libish, libish_emu and libfakefs from deps/ish (AOK-Workstation) for
# iOS, and copies the headers and resources the Minis target expects into
# deps/include/ish, deps/libs and deps/resources.
#
# AOJIT is off: AOK's JIT engine does not load ish-arm64's AOT images, so
# build_aot.sh links an empty libish_aot.a.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ISH_DIR="$SCRIPT_DIR/ish"
OUTPUT_LIBS="$SCRIPT_DIR/libs"
OUTPUT_INCLUDE="$SCRIPT_DIR/include"
OUTPUT_RESOURCES="$SCRIPT_DIR/resources"

BUILD_TYPE="release"
PLATFORMS="iphoneos"
for arg in "$@"; do
    case "$arg" in
        clean|debug|release) BUILD_TYPE="$arg" ;;
        --simulator) PLATFORMS="iphonesimulator" ;;
        --all) PLATFORMS="iphoneos iphonesimulator" ;;
        *) echo "Unknown argument: $arg (expected clean|debug|release, --simulator, --all)" >&2; exit 1 ;;
    esac
done
IOS_DEPLOYMENT_TARGET="14.0"

log_info()    { echo -e "\033[0;34mℹ️  $1\033[0m"; }
log_success() { echo -e "\033[0;32m✅ $1\033[0m"; }
log_warning() { echo -e "\033[1;33m⚠️  $1\033[0m"; }
log_error()   { echo -e "\033[0;31m❌ $1\033[0m" >&2; exit 1; }

check_prerequisites() {
    command -v python3 >/dev/null || log_error "Python 3 is required"
    command -v meson >/dev/null || log_error "Meson is required (pip3 install meson)"
    command -v ninja >/dev/null || log_error "Ninja is required (brew install ninja)"
    xcode-select -p >/dev/null || log_error "Xcode command line tools are required"
    log_success "Prerequisites check passed"
}

init_submodules() {
    log_info "Initializing AOK submodules..."
    cd "$ISH_DIR"
    git submodule update --init --recursive
    cd "$SCRIPT_DIR"
}

clean_build() {
    rm -rf "$ISH_DIR/build-ios" "$ISH_DIR/build-ios-sim"
    rm -rf "$OUTPUT_LIBS" "$OUTPUT_INCLUDE" "$OUTPUT_RESOURCES"
    log_success "Clean completed"
}

select_platform() {
    PLATFORM="$1"
    case "$PLATFORM" in
        iphoneos)
            BUILD_DIR="$ISH_DIR/build-ios"
            PLATFORM_LIBS="$OUTPUT_LIBS"
            MIN_VERSION_FLAG="-miphoneos-version-min=$IOS_DEPLOYMENT_TARGET"
            ;;
        iphonesimulator)
            BUILD_DIR="$ISH_DIR/build-ios-sim"
            PLATFORM_LIBS="$OUTPUT_LIBS/iphonesimulator"
            MIN_VERSION_FLAG="-mios-simulator-version-min=$IOS_DEPLOYMENT_TARGET"
            ;;
        *) log_error "Unknown platform: $PLATFORM" ;;
    esac
    CROSS_FILE="$BUILD_DIR/ios-cross.txt"
}

setup_cross_compile() {
    mkdir -p "$BUILD_DIR"
    IOS_SDK=$(xcrun --sdk "$PLATFORM" --show-sdk-path)
    # AOK uses engine=jit and guest_archs=[...]; no jit_emit or kernel options.
    cat > "$CROSS_FILE" << EOF
[binaries]
c = ['clang', '-arch', 'arm64', '-isysroot', '$IOS_SDK', '$MIN_VERSION_FLAG']
ar = 'ar'
strip = 'strip'
pkg-config = 'false'

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[built-in options]
c_args = []
c_link_args = ['-L$IOS_SDK/usr/lib']

[properties]
needs_exe_wrapper = true
sys_root = '$IOS_SDK'
library_dirs = ['$IOS_SDK/usr/lib']
EOF
    log_success "Cross-compilation file created"
}

build_ish() {
    cd "$ISH_DIR"
    MESON_BUILDTYPE="release"
    MESON_NDEBUG="true"
    if [ "$BUILD_TYPE" == "debug" ]; then
        MESON_BUILDTYPE="debug"
        MESON_NDEBUG="false"
    fi
    if [ ! -f "$BUILD_DIR/build.ninja" ]; then
        meson setup "$BUILD_DIR" \
            --cross-file "$CROSS_FILE" \
            --buildtype="$MESON_BUILDTYPE" \
            -Db_ndebug="$MESON_NDEBUG" \
            -Dlog="" \
            -Dlog_handler=nslog \
            -Dengine=jit \
            -Dguest_archs="['arm64']" \
            -Dfakefs_raw_names=true \
            -Dgpu=disabled \
            -Dnative_rust=disabled \
            -Dnative_zsh=disabled \
            -Dnative_dash=disabled \
            -Dnative_bash=disabled \
            -Dnative_helix=disabled
    else
        meson configure "$BUILD_DIR" \
            --buildtype="$MESON_BUILDTYPE" \
            -Db_ndebug="$MESON_NDEBUG"
    fi
    ninja -C "$BUILD_DIR" libish.a libish_emu.a libfakefs.a
    ninja -C "$BUILD_DIR" vdso/arm64/libvdso.so.elf || log_warning "VDSO build failed (may need LLVM)"
    cd "$SCRIPT_DIR"
    log_success "AOK libraries built for $PLATFORM"
}

copy_libs() {
    mkdir -p "$PLATFORM_LIBS"
    cp "$BUILD_DIR/libish.a" "$BUILD_DIR/libish_emu.a" "$BUILD_DIR/libfakefs.a" "$PLATFORM_LIBS/"
    bash "$SCRIPT_DIR/build_aot.sh"   # links an empty libish_aot.a when no images exist
}

copy_outputs() {
    mkdir -p "$OUTPUT_INCLUDE/ish" "$OUTPUT_RESOURCES"
    for d in emu kernel fs util platform; do
        mkdir -p "$OUTPUT_INCLUDE/ish/$d"
        cp "$ISH_DIR"/$d/*.h "$OUTPUT_INCLUDE/ish/$d/" 2>/dev/null || true
    done
    cp "$ISH_DIR/debug.h" "$ISH_DIR/misc.h" "$ISH_DIR/xX_main_Xx.h" "$OUTPUT_INCLUDE/ish/"
    if [ -f "$BUILD_DIR/cpu-offsets.h" ]; then
        cp "$BUILD_DIR/cpu-offsets.h" "$OUTPUT_INCLUDE/ish/"
    fi
    if [ -f "$BUILD_DIR/vdso/arm64/libvdso.so.elf" ]; then
        cp "$BUILD_DIR/vdso/arm64/libvdso.so.elf" "$OUTPUT_RESOURCES/"
    elif [ -f "$BUILD_DIR/vdso/libvdso.so.elf" ]; then
        cp "$BUILD_DIR/vdso/libvdso.so.elf" "$OUTPUT_RESOURCES/"
    fi
    log_success "Output files copied"
}

create_umbrella_header() {
    cat > "$OUTPUT_INCLUDE/ish/ish.h" << 'EOF'
#ifndef ISH_H
#define ISH_H
#include "misc.h"
#include "debug.h"
#include "kernel/init.h"
#include "kernel/task.h"
#include "kernel/calls.h"
#include "kernel/fs.h"
#include "kernel/memory.h"
#include "kernel/signal.h"
#include "kernel/errno.h"
#include "kernel/freeze_watch.h"
#include "fs/fd.h"
#include "fs/stat.h"
#include "fs/tty.h"
#include "fs/dev.h"
#include "fs/devices.h"
#include "emu/cpu.h"
#include "emu/tlb.h"
#include "emu/mmu.h"
#include "platform/platform.h"
#endif
EOF
}

main() {
    check_prerequisites
    for platform in $PLATFORMS; do
        if [ "$BUILD_TYPE" == "clean" ]; then clean_build; exit 0; fi
        init_submodules
        select_platform "$platform"
        setup_cross_compile
        build_ish
        copy_libs
        if [ "$PLATFORM" == "iphoneos" ] || [ ! -f "$OUTPUT_INCLUDE/ish/ish.h" ]; then
            copy_outputs
            create_umbrella_header
        fi
    done
    log_success "AOK iOS build complete"
}

main "$@"
