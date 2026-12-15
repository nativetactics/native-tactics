#!/usr/bin/env python3
"""Localization catalog & validator for Native Tactics (Localizable.xcstrings).

Parses L.t("en", "ru") calls across Sources/NativeTactics/*.swift, syncs static
strings into Resources/Localizable.xcstrings (Xcode 15+ String Catalog format),
and validates format specifiers and completeness across all languages.

Usage:
  l10n.py sync                  Extract L.t(...) from Swift sources into Localizable.xcstrings
  l10n.py check [--strict]      Validate L.t(...) pairs and Localizable.xcstrings
  l10n.py export LANG FILE      Export untranslated keys for LANG as JSON [{key, comment}]
  l10n.py import LANG FILE      Import translations {key: "text"} for LANG into catalog
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources/NativeTactics"
CATALOG = ROOT / "Resources/Localizable.xcstrings"

# Printf-style format specifiers (inspired by fxgl/steamac l10n.py)
SPEC = re.compile(r"%(?:(\d+)\$)?[-+ #0']*\d*(?:\.\d+)?(hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGaAcCsSp%])")
SWIFT_INTERP = re.compile(r"(?<!\\)\\\(")


def args_of(text: str) -> dict:
    """{position: normalized_conversion} of printf-style format specifiers; %% ignored."""
    out, seq = {}, 0
    for m in SPEC.finditer(text):
        if m[3] == "%":
            continue
        seq += 1
        pos = int(m[1]) if m[1] else seq
        conv = m[3].lower()
        out[pos] = "d" if conv in "diu" else ("f" if conv in "feg" else conv)
    return out


def _unescape_swift(raw: str) -> str:
    out = []
    i = 0
    n = len(raw)
    while i < n:
        ch = raw[i]
        if ch == "\\" and i + 1 < n:
            nxt = raw[i + 1]
            mapping = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\", "0": "\0"}
            if nxt in mapping:
                out.append(mapping[nxt])
                i += 2
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def _read_swift_string(src: str, pos: int):
    """Read a Swift double-quoted string literal starting at src[pos] == '\"'.
    Returns (raw_inner, next_pos, has_interpolation) or None."""
    n = len(src)
    if pos >= n or src[pos] != '"':
        return None
    # Skip multiline """ strings for simplicity
    if src[pos:pos + 3] == '"""':
        return None
    i = pos + 1
    buf = []
    has_interp = False
    while i < n:
        ch = src[i]
        if ch == "\\":
            if i + 1 < n and src[i + 1] == "(":
                has_interp = True
                # skip balanced parens inside \(...)
                depth = 1
                j = i + 2
                while j < n and depth > 0:
                    if src[j] == "(":
                        depth += 1
                    elif src[j] == ")":
                        depth -= 1
                    elif src[j] == '"':
                        # skip nested string literal inside interpolation
                        j += 1
                        while j < n and src[j] != '"':
                            if src[j] == "\\":
                                j += 1
                            j += 1
                    j += 1
                buf.append(src[i:j])
                i = j
                continue
            elif i + 1 < n:
                buf.append(src[i:i + 2])
                i += 2
                continue
        if ch == '"':
            return "".join(buf), i + 1, has_interp
        if ch == "\n":
            return None
        buf.append(ch)
        i += 1
    return None


def _skip_ws(src: str, pos: int) -> int:
    n = len(src)
    while pos < n and src[pos] in " \t\r\n":
        pos += 1
    return pos


def extract_all():
    """Return list of dicts: {file, line, en, ru, interpolated} for all L.t("...", "...") calls."""
    results = []
    for swift_file in sorted(SOURCES.glob("*.swift")):
        if swift_file.name in ("SelfTest.swift", "Stage4Tests.swift"):
            continue
        src = swift_file.read_text(encoding="utf-8")
        for m in re.finditer(r"\bL\.t\(", src):
            pos = _skip_ws(src, m.end())
            first = _read_swift_string(src, pos)
            if not first:
                continue
            raw_en, pos, interp_en = first
            pos = _skip_ws(src, pos)
            if pos >= len(src) or src[pos] != ",":
                continue
            pos = _skip_ws(src, pos + 1)
            second = _read_swift_string(src, pos)
            if not second:
                continue
            raw_ru, pos, interp_ru = second
            pos = _skip_ws(src, pos)
            if pos >= len(src) or src[pos] != ")":
                continue
            line = src.count("\n", 0, m.start()) + 1
            results.append({
                "file": swift_file.name,
                "line": line,
                "en": raw_en if interp_en else _unescape_swift(raw_en),
                "ru": raw_ru if interp_ru else _unescape_swift(raw_ru),
                "interpolated": interp_en or interp_ru,
            })
    return results


def load_catalog() -> dict:
    if CATALOG.is_file():
        return json.loads(CATALOG.read_text(encoding="utf-8"))
    return {"sourceLanguage": "en", "version": "1.0", "strings": {}}


def save_catalog(cat: dict):
    CATALOG.parent.mkdir(parents=True, exist_ok=True)
    # Deterministic sorted keys for clean git diffs
    ordered = {
        "sourceLanguage": cat.get("sourceLanguage", "en"),
        "strings": dict(sorted(cat.get("strings", {}).items())),
        "version": cat.get("version", "1.0"),
    }
    CATALOG.write_text(json.dumps(ordered, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def cmd_sync():
    calls = extract_all()
    existing = load_catalog()
    old_strings = existing.get("strings", {})
    new_strings = {}
    static_calls = [c for c in calls if not c["interpolated"]]

    by_key = {}
    for c in static_calls:
        key = c["en"]
        entry = by_key.setdefault(key, {"ru": c["ru"], "files": set()})
        entry["files"].add(c["file"])

    for key, info in sorted(by_key.items()):
        prev = old_strings.get(key, {})
        locs = dict(prev.get("localizations", {}))
        locs["en"] = {"stringUnit": {"state": "translated", "value": key}}
        locs["ru"] = {"stringUnit": {"state": "translated", "value": info["ru"]}}
        new_strings[key] = {
            "comment": ", ".join(sorted(info["files"])),
            "localizations": dict(sorted(locs.items())),
        }

    removed = set(old_strings.keys()) - set(new_strings.keys())
    added = set(new_strings.keys()) - set(old_strings.keys())
    save_catalog({"sourceLanguage": "en", "version": "1.0", "strings": new_strings})
    print(
        f"l10n: synced {len(new_strings)} static keys "
        f"(+{len(added)} added, -{len(removed)} removed; {len(calls) - len(static_calls)} interpolated L.t calls)"
    )
    return 0


def cmd_check(strict: bool):
    calls = extract_all()
    problems = []

    # 1. Check all L.t() calls in Swift code
    static_keys = {}
    for c in calls:
        loc_tag = f"{c['file']}:{c['line']}"
        if not c["en"].strip():
            problems.append(f"{loc_tag}: empty English string in L.t()")
        if not c["ru"].strip():
            problems.append(f"{loc_tag}: empty Russian string in L.t({c['en']!r})")
        if not c["interpolated"]:
            en_args = args_of(c["en"])
            ru_args = args_of(c["ru"])
            if en_args != ru_args:
                problems.append(f"{loc_tag}: format mismatch en={en_args} != ru={ru_args} for {c['en']!r}")
            static_keys[c["en"]] = c["ru"]

    # 2. Check Localizable.xcstrings
    if not CATALOG.is_file():
        problems.append(f"missing {CATALOG.relative_to(ROOT)} (run `python3 scripts/l10n.py sync`)")
    else:
        cat = load_catalog()
        if cat.get("sourceLanguage") != "en":
            problems.append("Localizable.xcstrings: expected English source language")
        strings = cat.get("strings", {})
        missing_in_cat = set(static_keys.keys()) - set(strings.keys())
        stale_in_cat = set(strings.keys()) - set(static_keys.keys())
        for k in sorted(missing_in_cat):
            problems.append(f"Localizable.xcstrings: missing key {k!r} (run `l10n.py sync`)")
        for k in sorted(stale_in_cat):
            problems.append(f"Localizable.xcstrings: stale key {k!r} (run `l10n.py sync`)")

        # Validate every language present in the catalog
        for k, entry in strings.items():
            locs = entry.get("localizations", {})
            want_args = args_of(k)
            # sync always writes both shipping locales. New community languages
            # may be imported incrementally and are checked where present.
            for required in ("en", "ru"):
                if required not in locs:
                    problems.append(f"Localizable.xcstrings: missing {required!r} for {k!r}")
            for lang, loc in locs.items():
                unit = loc.get("stringUnit", {})
                if unit.get("state") != "translated":
                    problems.append(f"Localizable.xcstrings: {lang} state={unit.get('state')!r} for {k!r}")
                val = unit.get("value", "")
                if lang == "en" and val != k:
                    problems.append(f"Localizable.xcstrings: source drift for {k!r}")
                if not val.strip():
                    problems.append(f"Localizable.xcstrings: {lang} empty value for {k!r}")
                got_args = args_of(val)
                if got_args != want_args:
                    problems.append(f"Localizable.xcstrings: {lang} format mismatch {got_args} != {want_args} for {k!r}")

    for p in problems:
        print("l10n: " + p, file=sys.stderr)
    if problems:
        print(f"l10n: {len(problems)} problem(s)", file=sys.stderr)
        return 1 if strict else 0
    print(f"l10n: OK ({len(static_keys)} catalog keys + {len(calls) - len([c for c in calls if not c['interpolated']])} interpolated calls)")
    return 0


def cmd_export(lang: str, out_path: Path):
    cat = load_catalog()
    todo = []
    for key, entry in sorted(cat.get("strings", {}).items()):
        unit = entry.get("localizations", {}).get(lang, {}).get("stringUnit", {})
        if unit.get("state") != "translated" or not unit.get("value", "").strip():
            todo.append({"key": key, "comment": entry.get("comment", "")})
    out_path.write_text(json.dumps(todo, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"l10n: exported {len(todo)} untranslated keys for {lang} → {out_path}")
    return 0


def cmd_import(lang: str, in_path: Path):
    cat = load_catalog()
    data = json.loads(in_path.read_text(encoding="utf-8"))
    strings = cat.setdefault("strings", {})
    updated, skipped = 0, []
    for key, val in data.items():
        if key not in strings:
            skipped.append(key)
            continue
        if isinstance(val, str) and val.strip():
            strings[key].setdefault("localizations", {})[lang] = {
                "stringUnit": {"state": "translated", "value": val}
            }
            updated += 1
    save_catalog(cat)
    print(f"l10n: imported {updated} keys for {lang} (skipped {len(skipped)} unknown)")
    return 0


def main():
    args = sys.argv[1:]
    if not args:
        raise SystemExit("usage: l10n.py sync | check [--strict] | export LANG FILE | import LANG FILE")
    cmd = args[0]
    if cmd == "sync":
        return cmd_sync()
    if cmd == "check":
        return cmd_check("--strict" in args[1:])
    if cmd == "export" and len(args) == 3:
        return cmd_export(args[1], Path(args[2]))
    if cmd == "import" and len(args) == 3:
        return cmd_import(args[1], Path(args[2]))
    raise SystemExit("usage: l10n.py sync | check [--strict] | export LANG FILE | import LANG FILE")


if __name__ == "__main__":
    sys.exit(main())
