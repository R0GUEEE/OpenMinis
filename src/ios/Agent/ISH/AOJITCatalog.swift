//
//  AOJITCatalog.swift
//  MinisApp
//
//  [T-ios-aojit] The AOT images linked into the app (AOJITImage.catalog),
//  how to probe a guest module against them, and the runtime report parser.
//  The settings screen is Views/Rootfs/AOJITSettingsView.swift.
//

import SwiftUI

/// The recorded build of a guest module: the AOT image linked into the app.
struct AOJITBuild: Equatable {
    /// Image file in deps/aot.
    let file: String
    /// NT_GNU_BUILD_ID of the recorded file. A file with this build-id runs
    /// fully from the image.
    let buildId: String
    /// Package the recorded file comes from.
    let package: String
    /// [T-aojit-pillow] The real file the build was recorded from, when it is
    /// not the image's `module` path: shared libraries are reached through a
    /// soname link (libz.so.1 -> libz.so.1.3.1) whose target changes with the
    /// version, and the runtime reports hits under the real path.
    var path: String? = nil
}

/// A guest module with an AOT image linked into the app. Keep in sync with
/// deps/aot/README.md.
///
/// [T-aojit-family] One image per module. The runtime (deps/ish
/// feat/aot-family-match) also lets an image serve OTHER versions of its
/// module: blocks whose code did not change are found by content and run from
/// the image, the rest is emulated. So the recorded build runs at full speed
/// and any version whose file name matches `family` gets part of the gain,
/// instead of carrying one image per version.
struct AOJITImage: Identifiable, Equatable {
    /// Short name shown as the row title.
    let name: String
    /// Guest module the image is matched against (the stable name for a
    /// shared library, e.g. its soname link).
    let module: String
    /// Programs in the Shell Container that run through that module.
    let binaries: String
    /// The build the image was recorded from.
    let build: AOJITBuild
    /// fnmatch() pattern over file names this image also serves (the image's
    /// own family pattern, written by gen.py: libz.so.1.3.1 -> "libz.so.1*").
    let family: String
    /// `apk add` spec that installs `build`, for modules the user installs
    /// themselves. nil for core packages bundled with the rootfs (musl,
    /// busybox, zlib, OpenSSL): their bundled builds are no longer in the
    /// repository, and other versions are served by family matching.
    let apkSpec: String?
    /// [T-aojit-restore] Plan B for core packages, only offered when the
    /// installed file is not in the image's family at all: put these packages
    /// back to the build bundled with the app, from the original signed Alpine
    /// packages in the app bundle (AOJITRestore/, run by restore.sh with a
    /// rollback download, a dry run and a rollback on failure).
    let restorePackages: [String]
    /// What the core package does, for the restore warning.
    let coreRole: LocalizedStringKey?
    /// Which commands get faster.
    let affects: LocalizedStringKey

    var id: String { module }
    /// Where the runtime reports the recorded build.
    var recordedPath: String { build.path ?? module }

    /// Whether a module file name belongs to this image's family.
    func servesFamily(_ fileName: String) -> Bool {
        fnmatch(family, fileName, 0) == 0
    }

    static let catalog: [AOJITImage] = [
        AOJITImage(
            name: "musl",
            module: "/lib/ld-musl-aarch64.so.1",
            binaries: "/lib/ld-musl-aarch64.so.1 (musl libc)",
            build: AOJITBuild(file: "aot_musl_1.2.6-r7.S", buildId: "fadc16421bbc67944a2345245acab0a52cbd9c82", package: "musl 1.2.6-r7"),
            family: "ld-musl-aarch64.so.1*",
            apkSpec: nil,
            restorePackages: ["musl", "musl-utils"],
            coreRole: "musl is the C library that almost every installed program is linked against.",
            affects: "Every dynamically linked program: the C library under git, curl, apk, python3, node and most other commands."
        ),
        AOJITImage(
            name: "BusyBox",
            module: "/bin/busybox",
            binaries: "/bin/busybox, /bin/sh",
            build: AOJITBuild(file: "aot_busybox_1.38.0-r13.S", buildId: "3d8585592f11d3673a845f8e322dbce28f2e5106", package: "busybox 1.38.0-r13"),
            family: "busybox",
            apkSpec: nil,
            restorePackages: ["busybox", "busybox-binsh", "ssl_client"],
            coreRole: "BusyBox provides /bin/sh and the basic commands (ls, cp, grep, sed and more).",
            affects: "The shell and core tools: sh scripts and loops, ls, cat, grep, sed, awk, find, sort, xargs, tar, gzip and other BusyBox commands."
        ),
        AOJITImage(
            name: "Python",
            module: "/usr/lib/libpython3.14.so.1.0",
            binaries: "/usr/bin/python3, /usr/bin/pip",
            build: AOJITBuild(file: "aot_python3_3.14.11-r0.S", buildId: "66aa832ccb7e34cc3352edc41dc3efc0fe1fe835", package: "python3 3.14.11-r0"),
            family: "libpython3.14.so.1*",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "python3 and pip: Python scripts, python3 -c one-liners and pip commands."
        ),
        AOJITImage(
            name: "Node.js",
            module: "/usr/bin/node",
            binaries: "/usr/bin/node, /usr/bin/npm, /usr/bin/npx",
            build: AOJITBuild(file: "aot_nodejs_26.15.1-r0.S", buildId: "e23cc38f45fd7ba42e70f3c3cc5a920f8fb5e0b2", package: "nodejs 26.15.1-r0"),
            family: "node",
            apkSpec: "nodejs=26.15.1-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "node, npm and npx: JavaScript scripts and Node-based CLI tools."
        ),
        AOJITImage(
            name: "Pillow",
            module: "/usr/lib/python3.14/site-packages/PIL/_imaging.cpython-314-aarch64-linux-musl.so",
            binaries: "PIL._imaging (python3 -c "from PIL import Image")",
            build: AOJITBuild(file: "aot_pillow_13.0.0-r0.S", buildId: "e08279ec8f03645a407c413afbbe1a45a9faac4a", package: "py3-pillow 13.0.0-r0"),
            family: "_imaging.cpython-314-aarch64-linux-musl.so",
            apkSpec: "py3-pillow=13.0.0-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Image processing with Pillow: opening and decoding images, resizing, filters such as blur and sharpen, and colour conversion."
        ),
        AOJITImage(
            name: "libwebp",
            module: "/usr/lib/libwebp.so.7",
            binaries: "/usr/lib/libwebp.so.7 (Pillow's WebP support)",
            build: AOJITBuild(file: "aot_libwebp_1.6.0-r0.S", buildId: "5bf1eac27c880567d45e9f14dcaa24fe25bc36df", package: "libwebp 1.6.0-r0", path: "/usr/lib/libwebp.so.7.2.0"),
            family: "libwebp.so.7*",
            apkSpec: "libwebp=1.6.0-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Saving and opening WebP images with Pillow. Much of libwebp is vector code that still runs emulated, so the gain is smaller."
        ),
        AOJITImage(
            name: "libjpeg-turbo",
            module: "/usr/lib/libjpeg.so.8",
            binaries: "/usr/lib/libjpeg.so.8 (Pillow's JPEG support)",
            build: AOJITBuild(file: "aot_libjpeg_3.1.3-r0.S", buildId: "f709037a5fed6ce4b169051af312732ab71c5856", package: "libjpeg-turbo 3.1.3-r0", path: "/usr/lib/libjpeg.so.8.3.2"),
            family: "libjpeg.so.8*",
            apkSpec: "libjpeg-turbo=3.1.3-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Saving and opening JPEG images with Pillow. Much of libjpeg-turbo is vector code that still runs emulated, so the gain is smaller."
        ),
        AOJITImage(
            name: "NumPy",
            module: "/usr/lib/python3.14/site-packages/numpy/_core/_multiarray_umath.cpython-314-aarch64-linux-musl.so",
            binaries: "numpy._core._multiarray_umath (python3 -c "import numpy")",
            build: AOJITBuild(file: "aot_numpy_2.5.5-r0.S", buildId: "f2569ebdd668b1a4f4979cd1966dbb80be52f87b", package: "py3-numpy 2.5.5-r0"),
            family: "_multiarray_umath.cpython-314-aarch64-linux-musl.so",
            apkSpec: "py3-numpy=2.5.5-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "NumPy array operations in Python: arithmetic on arrays, reductions such as sum and mean, sorting and indexing (also under pandas and matplotlib). Linear algebra runs in OpenBLAS, which has no image."
        ),
        AOJITImage(
            name: "zlib",
            module: "/usr/lib/libz.so.1",
            binaries: "/usr/lib/libz.so.1",
            build: AOJITBuild(file: "aot_zlib_1.4-r0.S", buildId: "cfb931b69d97a24021c95378d39275bf2485683f", package: "zlib 1.4-r0", path: "/usr/lib/libz.so.1.4"),
            family: "libz.so.1*",
            apkSpec: nil,
            restorePackages: [],
            coreRole: nil,
            affects: "Compression: PNG images, Python's zlib and gzip modules, pip unpacking packages, and other programs that use zlib."
        ),
        AOJITImage(
            name: "SQLite",
            module: "/usr/lib/libsqlite3.so.0",
            binaries: "/usr/lib/libsqlite3.so.0 (python3 sqlite3, node:sqlite)",
            build: AOJITBuild(file: "aot_sqlite_3.54.1-r1.S", buildId: "7c2f6350cec833193a262111ad42d0008e8951a5", package: "sqlite-libs 3.54.1-r1", path: "/usr/lib/libsqlite3.so.3.54.1"),
            family: "libsqlite3.so.0*",
            apkSpec: "sqlite-libs=3.54.1-r1",
            restorePackages: [],
            coreRole: nil,
            affects: "SQLite databases in Python (sqlite3), Node (node:sqlite) and other programs: inserts, indexed and range queries, full-text search and JSON functions."
        ),
        AOJITImage(
            name: "OpenSSL libcrypto",
            module: "/usr/lib/libcrypto.so.3",
            binaries: "/usr/lib/libcrypto.so.3 (python3 ssl/hashlib, curl, git, node)",
            build: AOJITBuild(file: "aot_libcrypto_3.5.10-r0.S", buildId: "89d2ff3eeba7f8ad145991d06607cb5074e92857", package: "libcrypto3 3.5.10-r0"),
            family: "libcrypto.so.3*",
            apkSpec: nil,
            restorePackages: [],
            coreRole: nil,
            affects: "HTTPS and cryptography: TLS handshakes, certificate checks and hashing (Python hashlib and ssl, curl, git, pip, node https). Bulk AES-GCM encryption gains little."
        ),
        AOJITImage(
            name: "OpenSSL libssl",
            module: "/usr/lib/libssl.so.3",
            binaries: "/usr/lib/libssl.so.3",
            build: AOJITBuild(file: "aot_libssl_3.5.10-r0.S", buildId: "eb7d9396fee9d24dbece430b7acce341cc592c0f", package: "libssl3 3.5.10-r0"),
            family: "libssl.so.3*",
            apkSpec: nil,
            restorePackages: [],
            coreRole: nil,
            affects: "The TLS protocol layer of HTTPS connections, used together with libcrypto; most of the HTTPS gain comes from libcrypto."
        ),
        AOJITImage(
            name: "PCRE2",
            module: "/usr/lib/libpcre2-8.so.0",
            binaries: "/usr/lib/libpcre2-8.so.0 (git grep -P, grep -P, rg -P)",
            build: AOJITBuild(file: "aot_pcre2_10.49-r0.S", buildId: "dc2b0abaae08acaad33b169ed1bc75c0c7b02575", package: "pcre2 10.49-r0", path: "/usr/lib/libpcre2-8.so.0.16.1"),
            family: "libpcre2-8.so.0*",
            apkSpec: "pcre2=10.49-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Only searches that ask for PCRE regular expressions explicitly: git grep -P, GNU grep -P and rg -P / --pcre2. ripgrep's default search does not use PCRE2 and does not benefit, and neither does jq (it uses another regex library)."
        ),
        AOJITImage(
            name: "OpenSSH ssh",
            module: "/usr/bin/ssh",
            binaries: "/usr/bin/ssh (also under scp, sftp, rsync and git over SSH)",
            build: AOJITBuild(file: "aot_ssh_10.6_p2-r0.S", buildId: "97a226c72ed7ee4d011665e7155dcc862ba61928", package: "openssh-client-default 10.6_p2-r0"),
            family: "ssh",
            apkSpec: "openssh-client-default=10.6_p2-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "ssh logins and remote commands, and every tool that connects through ssh: scp, sftp, rsync and git over SSH. Each new connection's handshake gets faster; the encryption of the data itself runs in libcrypto."
        ),
        AOJITImage(
            name: "OpenSSH scp",
            module: "/usr/bin/scp",
            binaries: "/usr/bin/scp",
            build: AOJITBuild(file: "aot_scp_10.6_p2-r0.S", buildId: "1dc1a446ef72a0d1b5414cc1cb579a460c6586dd", package: "openssh-client-common 10.6_p2-r0"),
            family: "scp",
            apkSpec: "openssh-client-common=10.6_p2-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Copying files with scp. Most of the gain comes from the ssh connection scp opens, which has its own image."
        ),
        AOJITImage(
            name: "Python json",
            module: "/usr/lib/python3.14/lib-dynload/_json.cpython-314-aarch64-linux-musl.so",
            binaries: "_json (import json)",
            build: AOJITBuild(file: "aot_py_json_3.14.11-r0.S", buildId: "a1d82af66c4470aa6cac49ca772927a2995ed297", package: "python3 3.14.11-r0"),
            family: "_json.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "json.loads and json.dumps in Python scripts and python3 -c one-liners."
        ),
        AOJITImage(
            name: "Python hashlib",
            module: "/usr/lib/python3.14/lib-dynload/_hashlib.cpython-314-aarch64-linux-musl.so",
            binaries: "_hashlib (import hashlib)",
            build: AOJITBuild(file: "aot_py_hashlib_3.14.11-r0.S", buildId: "f887898d73342a304f45734a924ec8d6d4b9f647", package: "python3 3.14.11-r0"),
            family: "_hashlib.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "hashlib digests such as sha256 and md5 in Python; the hashing itself runs in libcrypto."
        ),
        AOJITImage(
            name: "Python blake2",
            module: "/usr/lib/python3.14/lib-dynload/_blake2.cpython-314-aarch64-linux-musl.so",
            binaries: "_blake2 (import blake2)",
            build: AOJITBuild(file: "aot_py_blake2_3.14.11-r0.S", buildId: "fe37047a263c2d111c4e6ce7d1e04ab2bdd028b1", package: "python3 3.14.11-r0"),
            family: "_blake2.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "hashlib.blake2b and hashlib.blake2s in Python."
        ),
        AOJITImage(
            name: "Python struct",
            module: "/usr/lib/python3.14/lib-dynload/_struct.cpython-314-aarch64-linux-musl.so",
            binaries: "_struct (import struct)",
            build: AOJITBuild(file: "aot_py_struct_3.14.11-r0.S", buildId: "f4c2f02746c90b575eab21d77586ac925580ce6b", package: "python3 3.14.11-r0"),
            family: "_struct.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "struct.pack and struct.unpack: reading and writing binary data in Python."
        ),
        AOJITImage(
            name: "Python binascii",
            module: "/usr/lib/python3.14/lib-dynload/binascii.cpython-314-aarch64-linux-musl.so",
            binaries: "binascii (import binascii)",
            build: AOJITBuild(file: "aot_py_binascii_3.14.11-r0.S", buildId: "97b7481bdd4ede827e44ae1502b5fb36c93436b8", package: "python3 3.14.11-r0"),
            family: "binascii.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Base64, hex and CRC conversions in Python (base64 and binascii)."
        ),
        AOJITImage(
            name: "Python math",
            module: "/usr/lib/python3.14/lib-dynload/math.cpython-314-aarch64-linux-musl.so",
            binaries: "math (import math)",
            build: AOJITBuild(file: "aot_py_math_3.14.11-r0.S", buildId: "caa06f64307861ede3986856c6b85ad41a7bdc04", package: "python3 3.14.11-r0"),
            family: "math.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Python's math module."
        ),
        AOJITImage(
            name: "Python zlib",
            module: "/usr/lib/python3.14/lib-dynload/zlib.cpython-314-aarch64-linux-musl.so",
            binaries: "zlib (import zlib)",
            build: AOJITBuild(file: "aot_py_zlib_3.14.11-r0.S", buildId: "738e1b81e7ad6e63a38c0e2e36b33e6dbe507903", package: "python3 3.14.11-r0"),
            family: "zlib.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Compression in Python (zlib, gzip, zipfile); the compression itself runs in libz."
        ),
        AOJITImage(
            name: "Python socket",
            module: "/usr/lib/python3.14/lib-dynload/_socket.cpython-314-aarch64-linux-musl.so",
            binaries: "_socket (import socket)",
            build: AOJITBuild(file: "aot_py_socket_3.14.11-r0.S", buildId: "e6f3f1d2de43246ca4946880bc38c18d11a0f4f4", package: "python3 3.14.11-r0"),
            family: "_socket.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Network connections in Python: sockets, urllib, http.client and requests."
        ),
        AOJITImage(
            name: "Python select",
            module: "/usr/lib/python3.14/lib-dynload/select.cpython-314-aarch64-linux-musl.so",
            binaries: "select (import select)",
            build: AOJITBuild(file: "aot_py_select_3.14.11-r0.S", buildId: "c78cda093afff618bc65939e570508015e8cd91d", package: "python3 3.14.11-r0"),
            family: "select.cpython-314-aarch64-linux-musl.so",
            apkSpec: "python3=3.14.11-r0",
            restorePackages: [],
            coreRole: nil,
            affects: "Waiting on sockets and pipes in Python: subprocess, selectors and asyncio."
        ),
    ]
}

/// How the file in the container relates to the image.
enum AOJITModuleState: Equatable {
    case checking
    /// The recorded build: runs fully from the image.
    case matched(AOJITBuild)
    /// [T-aojit-family] Another version of the module (its file name is in
    /// the image's family): unchanged code runs from the image, the rest is
    /// emulated. `file` is the real file found, e.g. libz.so.1.3.2.
    case family(file: String)
    case notInstalled
    /// Not in the family at all: runs without AOJIT.
    case mismatch(found: String?)
}

/// Reads ELF build-ids straight from the rootfs data directory (host side,
/// no guest process), so the check works with the kernel idle.
enum AOJITModuleProbe {
    static func state(for image: AOJITImage) -> AOJITModuleState {
        let root = RootfsManager.shared.dataPath
        var path = image.module
        // [T-aojit-pillow] fakefs keeps a symlink as a small file holding its
        // target, so a soname link (libz.so.1 -> libz.so.1.3.1) is followed
        // here by hand.
        for _ in 0..<4 {
            let url = root.appendingPathComponent(String(path.dropFirst()))
            guard let handle = try? FileHandle(forReadingFrom: url) else { return .notInstalled }
            // Program headers and the note segment sit near the start of the file.
            let head = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
            try? handle.close()
            guard !head.isEmpty else { return .notInstalled }
            if let next = linkTarget(head, from: path) { path = next; continue }
            return match(buildId(inELF: head), file: (path as NSString).lastPathComponent, in: image)
        }
        return .mismatch(found: nil)
    }

    /// The target of a fakefs symlink stored as file content, resolved against
    /// the link's directory; nil for anything that is not such a link.
    static func linkTarget(_ d: Data, from path: String) -> String? {
        guard d.count < 1024, !d.starts(with: [0x7f, 0x45, 0x4c, 0x46]),
              let text = String(data: d, encoding: .utf8),
              !text.isEmpty, !text.contains("\0"), !text.contains("\n") else { return nil }
        if text.hasPrefix("/") { return text }
        let dir = (path as NSString).deletingLastPathComponent
        return (dir as NSString).appendingPathComponent(text)
    }

    /// The runtime's rule (deps/ish jit.c): the recorded build-id first, else
    /// the family pattern over the module's file name.
    static func match(_ found: String?, file: String, in image: AOJITImage) -> AOJITModuleState {
        if let found, found == image.build.buildId { return .matched(image.build) }
        if image.servesFamily(file) { return .family(file: file) }
        return .mismatch(found: found)
    }

    /// NT_GNU_BUILD_ID from the PT_NOTE segments of a 64-bit little-endian ELF.
    static func buildId(inELF d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 64, b[0] == 0x7f, b[1] == 0x45, b[2] == 0x4c, b[3] == 0x46, b[4] == 2 else { return nil }
        func u16(_ o: Int) -> Int { o + 2 <= b.count ? Int(b[o]) | Int(b[o + 1]) << 8 : 0 }
        func u32(_ o: Int) -> Int { o + 4 <= b.count ? (0..<4).reduce(0) { $0 | Int(b[o + $1]) << (8 * $1) } : 0 }
        func u64(_ o: Int) -> Int { o + 8 <= b.count ? (0..<8).reduce(0) { $0 | Int(b[o + $1]) << (8 * $1) } : 0 }
        let phoff = u64(0x20), phentsize = u16(0x36), phnum = u16(0x38)
        for i in 0..<phnum {
            let ph = phoff + i * phentsize
            guard u32(ph) == 4 else { continue }  // PT_NOTE
            var off = u64(ph + 8)
            let end = off + u64(ph + 32)
            while off + 12 <= min(end, b.count) {
                let namesz = u32(off), descsz = u32(off + 4), type = u32(off + 8)
                let desc = off + 12 + ((namesz + 3) & ~3)
                if type == 3, namesz == 4, desc + descsz <= b.count,
                   b[off + 12] == 0x47, b[off + 13] == 0x4e, b[off + 14] == 0x55 {  // "GNU"
                    return b[desc..<(desc + descsz)].map { String(format: "%02x", $0) }.joined()
                }
                off = desc + ((descsz + 3) & ~3)
            }
        }
        return nil
    }
}

/// Per-module line of the runtime's report: images accepted / rejected and
/// blocks / AOT hits / of which moved (see jit_describe in deps/ish).
struct AOJITRuntimeStatus {
    struct Coverage: Equatable {
        var blocks = 0
        /// Blocks installed from an image.
        var hits = 0
        /// Of those, found by content in another version (family matching).
        var moved = 0
    }
    var rejected: Set<String> = []
    var accepted: Set<String> = []
    var hits: [String: Coverage] = [:]
    var abi: String?

    /// Totals over every module file the image serves: the recorded file and
    /// any other version in its family (reported under its own real path).
    func coverage(for image: AOJITImage) -> Coverage? {
        let rows = hits.filter { $0.key == image.recordedPath || image.servesFamily(($0.key as NSString).lastPathComponent) }
        guard !rows.isEmpty else { return nil }
        return rows.values.reduce(into: Coverage()) { $0.blocks += $1.blocks; $0.hits += $1.hits; $0.moved += $1.moved }
    }

    init(report: String) {
        for raw in report.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let r = line.range(of: "(abi ") {
                abi = String(line[r.upperBound...].prefix { $0 != ")" })
            }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if parts.count >= 2, parts[0] == "ok" { accepted.insert(parts[1]) }
            if parts.count >= 2, parts[0].hasPrefix("rejected") { rejected.insert(parts[1]) }
            // "/path   blocks / hits / moved" (moved: family runtimes; absent before)
            if parts.count >= 4, parts[0].hasPrefix("/"), parts[2] == "/",
               let blocks = Int(parts[1]), let hit = Int(parts[3]) {
                let moved = parts.count >= 6 && parts[4] == "/" ? Int(parts[5]) ?? 0 : 0
                hits[parts[0]] = Coverage(blocks: blocks, hits: hit, moved: moved)
            }
        }
    }
}
