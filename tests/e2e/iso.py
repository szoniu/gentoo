#!/usr/bin/env python3
"""iso.py image.iso /path/in/the/image file — take one file out of an ISO 9660 image.

Without mounting it and without root. Names are compared whatever their case is and
without the ";1" that ISO 9660 puts at the end.
"""
import struct
import sys

SECTOR = 2048


def entries(iso, lba, size):
    iso.seek(lba * SECTOR)
    data = iso.read(size)
    pos = 0
    while pos < len(data):
        length = data[pos]
        if length == 0:  # the rest of the sector is empty
            pos = (pos // SECTOR + 1) * SECTOR
            continue
        rec = data[pos:pos + length]
        lba, = struct.unpack_from("<I", rec, 2)
        size, = struct.unpack_from("<I", rec, 10)
        name = rec[33:33 + rec[32]].decode("ascii", "replace")
        yield name.split(";")[0].rstrip(".").lower(), lba, size, bool(rec[25] & 2)
        pos += length


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    path, wanted, out = sys.argv[1:]
    with open(path, "rb") as iso:
        iso.seek(16 * SECTOR)
        pvd = iso.read(SECTOR)
        if pvd[1:6] != b"CD001":
            sys.exit("%s: not an ISO 9660 image" % path)
        lba, = struct.unpack_from("<I", pvd, 156 + 2)
        size, = struct.unpack_from("<I", pvd, 156 + 10)
        for part in wanted.strip("/").lower().split("/"):
            for name, e_lba, e_size, _ in entries(iso, lba, size):
                if name == part:
                    lba, size = e_lba, e_size
                    break
            else:
                sys.exit("%s: no %s in it" % (path, wanted))
        iso.seek(lba * SECTOR)
        with open(out, "wb") as dst:
            while size > 0:
                chunk = iso.read(min(size, 1 << 20))
                if not chunk:
                    sys.exit("%s: the image is cut short" % path)
                dst.write(chunk)
                size -= len(chunk)


if __name__ == "__main__":
    main()
