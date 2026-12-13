"""Pack only explicitly supplied game captures from one run. Never takes or uploads screenshots."""
import argparse
import os
from pathlib import Path
import re
import stat
import tempfile
import zipfile


def number(path):
    match = re.search(r"(?<![0-9])([0-9]{1,20})\.png\Z", path.name, re.I)
    if not match:
        raise ValueError(f"{path.name}: expected a frame number before .png")
    return int(match[1])


def pack(output, failure, successes, limit=16 << 20):
    """Prioritize the failed frame and nearest good one, breaking ties in favor of earlier frames."""
    if not (0 < limit <= 1 << 30):
        raise ValueError("limit must be between 1 byte and 1 GiB")
    failed = number(failure)
    by_frame = {failed: failure}
    for path in successes:
        n = number(path)
        if n in by_frame:
            raise ValueError(f"duplicate frame {n}")
        by_frame[n] = path
    if len(by_frame) < 2:
        raise ValueError("one known good frame is required")
    # Stored PNGs in a seekable ZIP with ASCII names, no comments, extras or ZIP64.
    # Account for the end record as well as both copies of each name and header.
    total = 22
    names = []
    with tempfile.NamedTemporaryFile(dir=output.parent) as tmp:
        with zipfile.ZipFile(tmp, "w", allowZip64=False) as archive:
            for n in sorted(by_frame, key=lambda x: (abs(x - failed), x)):
                path = by_frame[n]
                name = f"{'failed' if n == failed else 'ok'}-{n}.png"
                info = path.lstat()
                if not stat.S_ISREG(info.st_mode):
                    raise ValueError(f"not a regular file: {path.name}")
                needed = info.st_size + 76 + 2 * len(name)
                if total + needed > limit:
                    if len(names) < 2:
                        raise ValueError("failed frame and nearest good frame exceed archive budget")
                    continue
                with path.open("rb") as src:
                    if not os.path.samestat(info, os.fstat(src.fileno())) or info.st_size < 45:
                        raise ValueError(f"incomplete capture: {path.name}")
                    start = src.read(16)
                    src.seek(-12, os.SEEK_END)
                    if (start != b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" or
                            src.read(12) != b"\0\0\0\0IEND\xaeB\x60\x82"):
                        raise ValueError(f"incomplete PNG: {path.name}")
                    src.seek(0)
                    remaining = info.st_size
                    with archive.open(name, "w") as dst:
                        while remaining:
                            block = src.read(min(remaining, 256 << 10))
                            if not block:
                                raise ValueError("capture truncated during copy")
                            dst.write(block)
                            remaining -= len(block)
                    if src.read(1) or os.fstat(src.fileno()).st_mtime_ns != info.st_mtime_ns:
                        raise ValueError("capture changed during copy")
                names.append(name)
                total += needed
                if len(names) == 65535:
                    break
        tmp.flush()
        if total != os.fstat(tmp.fileno()).st_size or total > limit:
            raise ValueError("archive size check failed")
        os.link(tmp.name, output)  # Atomic, never replace an existing report.
    return names


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("output", type=Path)
    cli.add_argument("--failed", type=Path, required=True)
    cli.add_argument("--ok", nargs="+", type=Path, required=True)
    cli.add_argument("--bytes", type=int, default=16 << 20)
    args = cli.parse_args()
    try:
        for entry in pack(args.output, args.failed, args.ok, args.bytes):
            print(entry)
    except (ValueError, OSError) as exc:
        cli.error(str(exc))
