#!/usr/bin/env python3
"""Import a Linux rootfs tarball into an iSH fakefs, from inside the guest.

    fakefs_import.py --tar T.tar.gz --dest D [--arch-tag aarch64]
                     [--shared var/minis/workspace,...]
                     [--hostname H] [--timezone Area/City]
                     [--dns 1.1.1.1,8.8.8.8] [--repositories R]

A guest-side port of ios-linuxkit's `tools/fakefsify`, which is a host tool:
it needs libarchive and the build tree, so it cannot run in the iOS sandbox.
Doing the unpack here costs one pass over the files and nothing else, and the
fakefs it leaves behind is the layout the kernel expects: `data/` next to
`meta.db`, guest paths as absolute keys, `ish_stat` blobs, user_version 3.

`--dest` is the image directory itself. The app passes a staging directory
under its own Documents tree (reached from the guest by walking up from the
bound workspace) and promotes it to `linuxkit/<name>` once this exits 0, so a
failed unpack never leaves something that looks bootable.

Prints `LKPROG <phase> <done> <total>` on stdout; diagnostics on stderr.
`--list` prints the number of members and exits, which is how the app sizes
the unpacking progress before it starts.
"""

import argparse
import os
import sqlite3
import struct
import sys
import tarfile
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS meta (id integer unique default 0, db_inode integer);
INSERT INTO meta (db_inode) SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM meta);
CREATE TABLE IF NOT EXISTS stats (inode integer primary key, stat blob);
CREATE TABLE IF NOT EXISTS paths (path blob primary key, inode integer references stats(inode));
CREATE INDEX IF NOT EXISTS inode_to_path on paths (inode, path);
"""

CHUNK = 1 << 20


def log(msg):
    sys.stderr.write("lk: %s\n" % msg)
    sys.stderr.flush()


def progress(phase, done, total):
    sys.stdout.write("LKPROG %s %d %d\n" % (phase, done, total))
    sys.stdout.flush()


def normalize(name):
    """'/a//b/./c' -> '/a/b/c'; returns None if the name escapes the root.

    Mirrors fakefsify's path_normalize, including its refusal of '..'.
    """
    parts = []
    for part in name.replace("\\", "/").split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            return None
        parts.append(part)
    return "/" + "/".join(parts) if parts else ""


def host_path(root, guest_path):
    return os.path.join(root, guest_path.lstrip("/"))



def ensure_parents(root, guest_path):
    missing = []
    parent = os.path.dirname(guest_path)
    while parent and parent != "/" and not os.path.isdir(host_path(root, parent)):
        missing.append(parent)
        parent = os.path.dirname(parent)
    for directory in reversed(missing):
        try:
            os.makedirs(host_path(root, directory), exist_ok=True)
        except OSError as exc:
            if exc.errno != 17:  # EEXIST
                raise


def archive_mode(member):
    """tarfile exposes permissions separately from the POSIX file type."""
    if member.isdir():
        kind = 0o040000
    elif member.issym():
        kind = 0o120000
    elif member.isfifo():
        kind = 0o010000
    elif member.ischr():
        kind = 0o020000
    elif member.isblk():
        kind = 0o060000
    else:
        kind = 0o100000
    return kind | (member.mode & 0o7777)


def stat_blob(mode, uid, gid, rdev=0):
    # struct ish_stat { uint32 mode, uid, gid, rdev }
    return struct.pack("<IIII", mode & 0xFFFFFFFF, uid & 0xFFFFFFFF,
                       gid & 0xFFFFFFFF, rdev & 0xFFFFFFFF)


def insert_stat(db, blob):
    db.execute("INSERT INTO stats (stat) VALUES (?)", (blob,))
    return db.execute("SELECT last_insert_rowid()").fetchone()[0]


def insert_path(db, guest_path, inode):
    db.execute("INSERT OR REPLACE INTO paths (path, inode) VALUES (?, ?)",
               (guest_path.encode("utf-8", "surrogateescape"), inode))


def path_inode(db, guest_path):
    row = db.execute("SELECT path FROM paths WHERE path = ?",
                     (guest_path.encode("utf-8", "surrogateescape"),)).fetchone()
    return row is not None


def configure(root, hostname=None, timezone=None, dns=None, repositories=None):
    """Write settings that are plain files, so no guest process is needed."""
    changed = {}
    if hostname:
        hostname = hostname.strip()
        etc = os.path.join(root, "etc")
        os.makedirs(etc, exist_ok=True)
        with open(os.path.join(etc, "hostname"), "w") as handle:
            handle.write(hostname + "\n")
        changed["/etc/hostname"] = 0o100644 | 0o644
        hosts = os.path.join(etc, "hosts")
        if os.path.exists(hosts):
            with open(hosts) as handle:
                lines = [line for line in handle.read().splitlines()
                         if not line.startswith("127.0.1.1")]
            lines.append("127.0.1.1\t%s" % hostname)
            with open(hosts, "w") as handle:
                handle.write("\n".join(lines) + "\n")
            changed["/etc/hosts"] = 0o100644 | 0o644
    if timezone:
        source = os.path.join(root, "usr/share/zoneinfo", timezone)
        if os.path.exists(source):
            # fakefsify stores a symlink's target as regular host-file bytes
            # and marks it S_IFLNK in meta.db. Keep that representation; a host
            # symlink can escape the image during app-side file operations.
            with open(os.path.join(root, "etc/localtime"), "w") as handle:
                handle.write("/usr/share/zoneinfo/" + timezone)
            changed["/etc/localtime"] = 0o120777 | 0o777
        else:
            log("timezone %s is missing from this image; /etc/localtime unchanged" % timezone)
        with open(os.path.join(root, "etc/timezone"), "w") as handle:
            handle.write(timezone + "\n")
        changed["/etc/timezone"] = 0o100644 | 0o644
    if dns:
        path = os.path.join(root, "etc/resolv.conf")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as handle:
            handle.write("".join("nameserver %s\n" % entry for entry in dns))
        changed["/etc/resolv.conf"] = 0o100644 | 0o644
    if repositories:
        path = os.path.join(root, "etc/apk/repositories")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as handle:
            handle.write("".join(url.rstrip("/") + "\n" for url in repositories))
        changed["/etc/apk/repositories"] = 0o100644 | 0o644
    return changed


def set_path_mode(db, root, guest_path, mode):
    parts = guest_path.strip("/").split("/")
    for depth in range(1, len(parts) + 1):
        current = "/" + "/".join(parts[:depth])
        if path_inode(db, current):
            continue
        host = host_path(root, current)
        if depth < len(parts):
            os.makedirs(host, exist_ok=True)
            actual_mode = os.stat(host).st_mode & 0o170000 | 0o755
        else:
            actual_mode = mode
        insert_path(db, current, insert_stat(db, stat_blob(actual_mode, 0, 0)))
    row = db.execute("SELECT inode FROM paths WHERE path = ?",
                     (guest_path.encode("utf-8", "surrogateescape"),)).fetchone()
    if row is None:
        return
    inode = row[0]
    stat_row = db.execute("SELECT stat FROM stats WHERE inode = ?", (inode,)).fetchone()
    if stat_row is None or len(stat_row[0]) != 16:
        return
    old = struct.unpack("<IIII", stat_row[0])
    db.execute("UPDATE stats SET stat = ? WHERE inode = ?",
               (stat_blob(mode, old[1], old[2], old[3]), inode))


def finalize_database(db):
    """Leave meta.db in the file format the shipped images use.

    Header bytes 18/19 = 2 (WAL) is the field that matters: sqlite rewrites
    the header on every mode switch and VACUUM, so the last thing to touch the
    file has to be a committed WAL write, or the image reaches the kernel
    looking like rollback-journal format.
    """
    db.execute("vacuum")
    db.execute("pragma user_version=3")
    # A WAL commit writes the header in place on its first frame. A write that
    # reuses a row guarantees one without checkpointing, so the image is
    # complete with no -wal/-shm siblings left beside it.
    db.execute("insert or replace into meta (id, db_inode) values (0, 0)")
    db.close()


def count_members(tar_path):
    with tarfile.open(tar_path, "r:*") as tar:
        total = sum(1 for _ in tar)
    progress("count", total, total)
    return 0


def import_tar(tar_path, dest, arch_tag, shared, configuration):
    root = os.path.join(dest, "data")
    os.makedirs(root, exist_ok=True)

    db = sqlite3.connect(os.path.join(dest, "meta.db"), isolation_level=None)
    db.execute("pragma page_size=4096")
    # `PRAGMA encoding` is a no-op on an existing database and sqlite3 refuses
    # it on some builds (Python exposes no error class for "no such pragma",
    # it raises sqlite3.OperationalError). The schema is created with the
    # connection's default UTF-8 encoding anyway, so tolerating the refusal
    # is correct and keeps the import from dying on its first statement.
    try:
        db.execute("pragma encoding='UTF-8'")
    except sqlite3.DatabaseError as exc:
        log("pragma encoding skipped: %s" % exc)
    db.execute("pragma journal_mode=wal")
    db.executescript(SCHEMA)

    started = time.time()
    entries = skipped = 0

    try:
        tar = tarfile.open(tar_path, "r:*")
    except (tarfile.TarError, OSError) as exc:
        log("cannot open %s: %s" % (tar_path, exc))
        db.close()
        return 2

    try:
        return unpack(tar, db, root, dest, arch_tag, shared, configuration, started)
    except Exception as exc:  # noqa: BLE001 - reported, never a dirty image
        # Anything unexpected mid-unpack leaves an uncommitted WAL behind; the
        # app rejects the staging directory on a non-zero exit, but a rolled
        # back transaction keeps the failure diagnosable instead of a `-wal`
        # file that never got checkpointed.
        log("import failed: %s: %s" % (type(exc).__name__, exc))
        try:
            db.execute("ROLLBACK")
        except sqlite3.DatabaseError:
            pass
        db.close()
        return 2


def unpack(tar, db, root, dest, arch_tag, shared, configuration, started):
    entries = skipped = 0
    db.execute("BEGIN")
    with tar:
        for member in tar:
            guest_path = normalize(member.name)
            if guest_path is None:
                log("skipped path traversal: %s" % member.name)
                skipped += 1
                continue
            if guest_path == "":
                insert_path(db, "", insert_stat(db, stat_blob(archive_mode(member), member.uid, member.gid)))
                entries += 1
                continue

            ensure_parents(root, guest_path)
            target = host_path(root, guest_path)
            mode = archive_mode(member)

            try:
                if member.islnk():
                    link = normalize(member.linkname)
                    if link is None:
                        log("skipped hardlink out of tree: %s -> %s" % (member.name, member.linkname))
                        skipped += 1
                        continue
                    try:
                        os.link(host_path(root, link), target)
                    except OSError as exc:
                        if exc.errno != 17:
                            log("hardlink %s: %s" % (guest_path, exc))
                    # A link shares its target's inode, exactly as fakefsify
                    # does it, so a later stat of either path agrees.
                    row = db.execute("SELECT inode FROM paths WHERE path = ?", (link.encode(),)).fetchone()
                    inode = row[0] if row else insert_stat(db, stat_blob(mode, member.uid, member.gid))
                    insert_path(db, guest_path, inode)
                    entries += 1
                    continue

                if member.isdir():
                    os.makedirs(target, exist_ok=True)
                elif member.issym():
                    # fakefsify stores the link target as bytes in a regular
                    # host file, while meta.db records S_IFLNK. The kernel's
                    # readlink path reads those bytes. Never create host
                    # symlinks: on iOS a dangling link can resolve into the
                    # app bundle, and an archive link could escape the image.
                    with open(target, "wb") as sink:
                        sink.write(member.linkname.encode("utf-8", "surrogateescape"))
                    os.chmod(target, 0o777)

                elif member.isfifo():
                    if not os.path.lexists(target):
                        os.mkfifo(target, 0o666)
                elif member.ischr() or member.isblk():
                    # No mknod in the sandbox. The guest kernel builds /dev
                    # itself, so the image loses nothing it uses.
                    skipped += 1
                    continue
                elif member.isreg():
                    with tar.extractfile(member) as source, open(target, "wb") as sink:
                        while True:
                            chunk = source.read(CHUNK)
                            if not chunk:
                                break
                            sink.write(chunk)
                    # The archive's permission bits live in meta.db, not on
                    # the host file. fakefsify creates host files readable by
                    # the app and records their guest mode separately; doing
                    # the same prevents a guest 000/0700 file from becoming
                    # unreadable to later app-side file operations.
                    try:
                        os.utime(target, (member.mtime, member.mtime))
                    except (OSError, OverflowError, ValueError):
                        pass
                else:
                    skipped += 1
                    continue
            except OSError as exc:
                log("unpack %s: %s" % (guest_path, exc))
                skipped += 1
                continue

            insert_path(db, guest_path, insert_stat(db, stat_blob(mode, member.uid, member.gid)))
            entries += 1
            if entries % 100 == 0:
                progress("unpacking", entries, 0)

    if not path_inode(db, ""):
        root_mode = os.stat(root).st_mode & 0o170000 | 0o755
        insert_path(db, "", insert_stat(db, stat_blob(root_mode, 0, 0)))

    progress("metadata", entries, entries)
    db.execute("COMMIT")

    for guest_dir in [entry.strip().strip("/") for entry in shared if entry.strip()]:
        directory = host_path(root, "/" + guest_dir)
        os.makedirs(directory, exist_ok=True)
        # Register every level, not just the leaf: a directory that exists on
        # disk but has no row is invisible from inside the container, so
        # /var/minis/workspace would work while /var/minis itself did not.
        parts = guest_dir.split("/")
        for depth in range(1, len(parts) + 1):
            candidate = "/" + "/".join(parts[:depth])
            if path_inode(db, candidate):
                continue
            mode = os.stat(host_path(root, candidate)).st_mode & 0o170000 | 0o755
            insert_path(db, candidate, insert_stat(db, stat_blob(mode, 0, 0)))
    if shared:
        progress("shared", len(shared), len(shared))

    configured = configure(root, **configuration)
    for guest_path, mode in configured.items():
        set_path_mode(db, root, guest_path, mode)

    with open(os.path.join(dest, ".arch"), "w") as handle:
        handle.write(arch_tag + "\n")

    finalize_database(db)
    progress("finish", 1, 1)
    log("%d entries, %d skipped, %.1fs" % (entries, skipped, time.time() - started))
    return 0


def main(argv):
    parser = argparse.ArgumentParser(description="rootfs tarball -> iSH fakefs")
    parser.add_argument("--tar", required=True)
    parser.add_argument("--dest", required=True, help="image directory (data/ + meta.db)")
    parser.add_argument("--arch-tag", default="aarch64")
    parser.add_argument("--shared", default="", help="comma-separated guest dirs to create")
    parser.add_argument("--hostname")
    parser.add_argument("--timezone")
    parser.add_argument("--dns", default="", help="comma-separated resolvers")
    parser.add_argument("--repositories", default="", help="newline-separated apk repo URLs")
    parser.add_argument("--list", action="store_true", help="count archive members and exit")
    args = parser.parse_args(argv)

    if args.list:
        return count_members(args.tar)

    configuration = dict(
        hostname=args.hostname,
        timezone=args.timezone or None,
        dns=[entry.strip() for entry in args.dns.split(",") if entry.strip()],
        repositories=[entry.strip() for entry in args.repositories.splitlines() if entry.strip()],
    )
    return import_tar(args.tar, os.path.abspath(args.dest), args.arch_tag,
                      [entry for entry in args.shared.split(",") if entry.strip()],
                      configuration)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
