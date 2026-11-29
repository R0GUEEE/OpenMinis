# LinuxKit image tools

This folder is the developer-side companion to **Rootfs Management → Linux Images** in OpenMinis. The app stores each image as a normal iSH fakefs (`data/` + `meta.db`), keeps profiles side by side, verifies checksums before import, and switches the boot image on the next app launch.

## Quick start

```sh
# Show what is installed
./deps/linuxkit/linuxkit.sh list

# Resolve today's newest Alpine minirootfs and its mirror-published SHA-256
./deps/linuxkit/linuxkit.sh remote latest

# Install it as a profile (download → verify → import → consistency check)
./deps/linuxkit/linuxkit.sh install alpine-3.24 --alpine v3.24

# Check one image or every image
./deps/linuxkit/linuxkit.sh verify alpine-3.24
./deps/linuxkit/linuxkit.sh verify all

# Inspect its provenance, filesystem count and checksum
./deps/linuxkit/linuxkit.sh show alpine-3.24
```

`--root DIR` points the utility at another profile store; `LINUXKIT_ROOT` is the equivalent environment variable. By default, profiles live at `deps/linuxkit/images/` in the checkout. The iOS app uses its own Documents image store through the in-app installer.

## Other sources

```sh
# Import a tar.gz or tar.xz you already have
./deps/linuxkit/linuxkit.sh import debian-bookworm debian-rootfs.tar.xz --sha256 <hex>

# Direct URL; include --sha256 when the publisher supplies one
./deps/linuxkit/linuxkit.sh install custom --url https://example.net/rootfs.tar.gz --sha256 <hex>

# Export only paths represented in fakefs metadata, including symlinks
./deps/linuxkit/linuxkit.sh export debian-bookworm debian-bookworm.tar.gz
```

Downloads resume after a dropped connection. `.tar`, `.tar.xz`, `.tar.bz2` and `.tar.zst` are converted to gzip before invoking ios-linuxkit's `fakefsify`, which reads gzip-filtered tar archives. Every install records `linuxkit.json` beside the fakefs and `verify` checks both directions: fakefs rows with no file, and files with no metadata row.

## Building the C tools

The repository's `deps/ish` is a submodule and may be empty until checked out. Build the stand-alone host importer/exporter without building the full kernel:

```sh
git submodule update --init deps/ish
./deps/linuxkit/fakefsify-local.sh
```

This produces `deps/build/fakefsify` and `deps/build/unfakefsify`; the same executable chooses import or export from its name. The helper runs a tiny round-trip check after linking.

## App-side importer

`src/ios/Developer/LinuxKit/fakefs_import.py` is stdlib-only and runs inside the active Shell Container so it can write its result into the mounted session workspace. It records file types, ownership, modes and hardlinks in the iSH fakefs database; symbolic-link targets are stored as regular host-file bytes with `S_IFLNK` metadata, matching ios-linuxkit's importer and the kernel's readlink implementation.

The app's `EmbeddedLinuxKitImporter.swift` is generated from that Python source:

```sh
python3 scripts/embed_linuxkit_importer.py
python3 scripts/embed_linuxkit_importer.py --check
```

CI runs `--check` before the iOS archive, so a stale embedded program cannot ship. The guest needs Python 3 for unpack; the app installs it into the currently running container with its native package manager if absent. The imported profile itself is left untouched by that bootstrap.

## Runtime constraint

iSH mounts one fakefs per app process and cannot switch it in place. Selecting a profile while the kernel is running marks it for the next launch. `/var/minis` data is session-backed outside each profile, so switching images does not move or erase chat files.
