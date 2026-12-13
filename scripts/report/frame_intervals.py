"""Count distinct frames over 33 ms in ONE session of NVN TSV or [slowframe] output.

The engine's adaptive [slowframe] filter can omit intervals. Use a full TSV
for the exact total. Do not mix GPU presentation intervals and CPU timings.
"""
import argparse
import json
from decimal import Decimal, InvalidOperation


def summarize(lines, metric="@presented_ms"):
    seen, late = set(), set()
    filtered = False
    for line in lines:
        if "[slowframe]\t" in line:
            filtered = True
            fields = line.partition("[slowframe]\t")[2].strip().split("\t")
            number = fields[0]
            values = [f[len(metric) + 1:] for f in fields[1:] if f.startswith(metric + "=")]
        else:
            fields = line.rstrip().split("\t")
            if len(fields) != 3 or fields[1] != metric:
                continue
            number, values = fields[0], fields[2:]
        if not (number.isascii() and number.isdigit() and len(number) <= 20):
            continue
        key = int(number)
        for value in values:
            try:
                interval = Decimal(value)
            except InvalidOperation:
                continue
            if not interval.is_finite() or interval <= 0:
                continue
            seen.add(key)
            if interval > 33:
                late.add(key)
    return dict(metric=metric, measured=len(seen), above_33_ms=len(late), filtered_log=filtered)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=argparse.FileType("r", encoding="utf-8", errors="replace"))
    parser.add_argument("--cpu", action="store_true", help="use CPU present calls for headless sessions")
    args = parser.parse_args()
    with args.session as source:
        print(json.dumps(summarize(source, "@frame_ms" if args.cpu else "@presented_ms")))
