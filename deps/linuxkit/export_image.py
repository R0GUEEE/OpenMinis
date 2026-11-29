#!/usr/bin/env python3
"""Write a fakefs back out as a tar.gz a `fakefs-import` can read again.

    export_image.py <image-dir> <out.tar.gz>

The archive is rebuilt from `meta.db`, not from `data/`, for the same reason
the importer writes rows as it goes: a file in `data/` with no row is not part
of the image, and exporting it would make the round trip disagree with what
the container sees.

One deliberate deviation from ios-linuxkit's `unfakefsify`: dangling symlinks
are exported as symlinks (it aborts on them, because on macOS reading a
dangling link succeeds). Anything can be a dangling link here - /etc/mtab,
every /usr/bin/*.applet in Alpine - so aborting would make export useless on
a stock image.
"""
import os
import sqlite3
import stat
import struct
import sys
import tarfile


def main(argv):
    if len(argv) != 2:
        sys.stderr.write(__doc__)
        return 2
    image, out = argv
    root = os.path.join(image, "data")
    db = sqlite3.connect(os.path.join(image, "meta.db"))
    rows = db.execute(
        "select path, stat from paths join stats using (inode) order by path").fetchall()

    if os.path.exists(out):
        os.remove(out)

    written = 0
    with tarfile.open(out, "w:gz", format=tarfile.PAX_FORMAT) as tar:
        for path, blob in rows:
            name = path.decode("utf-8", "surrogateescape")
            host = os.path.join(root, name.lstrip("/"))
            # Modes are stored as the archive writer's 32-bit word; the low
            # bits are the permission bits either way.
            full_mode = struct.unpack("<I", blob[:4])[0]
            mode = full_mode & 0o7777
            info = tarfile.TarInfo("./" + name.lstrip("/") if name else "./")
            info.mode = mode or 0o644
            info.uid = struct.unpack("<I", blob[4:8])[0]
            info.gid = struct.unpack("<I", blob[8:12])[0]
            if stat.S_ISLNK(full_mode):
                info.type = tarfile.SYMTYPE
                with open(host, "rb") as link_target:
                    info.linkname = link_target.read().decode("utf-8", "surrogateescape")
                info.mode = 0o777
                tar.addfile(info)
            elif stat.S_ISDIR(full_mode):
                info.type = tarfile.DIRTYPE
                tar.addfile(info)
            elif stat.S_ISREG(full_mode):
                info.size = os.path.getsize(host)
                with open(host, "rb") as handle:
                    tar.addfile(info, handle)
            else:
                continue
            written += 1

    print("wrote %s (%d entries)" % (out, written))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
