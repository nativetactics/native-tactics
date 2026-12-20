"""Run with python3 -IB test_kingdom_bindings.py /path/to/derived-nxnative. No game files needed."""
import json
import os
from pathlib import Path
import re
import runpy
import struct
import sys
import unittest
from unittest.mock import patch

HOST = Path(__file__).resolve().parents[1]
REL = "games/010067300059A000/patches.py"
BID = "3b39e0c06b8841f1baf0ea4d54286bfe"
MARKERS = ("NT5AALLO", "NT5BMOUS", "NT5BUITK", "NT5BINVR", "NT5BTAC1", "NT5BTAC2")
DERIVED = HOST.parent / "derived-nxnative"


class Buffer:
    def __init__(self, base):
        self.base = base
        self.data = bytearray()
        self.sites = set()
        self.registered = set()

    def site(self, location, original):
        if not bytes.fromhex(original):
            raise ValueError("missing site check")
        self.sites.add(location)

    def put(self, location, code, description):
        if location not in self.sites or location in self.registered or not description or not code:
            raise ValueError("missing or duplicate site")
        self.registered.add(location)

    def here(self):
        return self.base + len(self.data)

    def emit(self, word):
        self.data += struct.pack("<I", word)


class KingdomBindings(unittest.TestCase):
    def profile(self, platform):
        env = {} if platform is None else {"DM_PLATFORM": platform}
        with patch.dict(os.environ, env, clear=True):
            return runpy.run_path(str(DERIVED / "dm" / REL))

    def test_installed_as_new_profile(self):
        rule = json.loads((HOST / "patches/99zzzzzzzz_mario_guest.json").read_text())
        self.assertTrue(rule["create"])
        self.assertEqual(rule["file"], "dm/" + REL)
        self.assertIn({"src": REL, "dst": rule["file"]}, rule["copy_into"])
        self.assertEqual((HOST / REL).read_bytes(), (DERIVED / "dm" / REL).read_bytes())
        builder = (DERIVED / "scripts/build_ipa_from_nsp.py").read_text()
        self.assertIn("'nt-kingdom-battle-bindings-v1', nt_mario_mac", builder)
        self.assertIn("'dm/" + REL + "'", builder)

    def test_no_ios_or_implicit_binding(self):
        for name in (None, "ios", "android"):
            with self.subTest(platform=name):
                game = self.profile(name)
                for field in ("STUBS", "OBS"):
                    self.assertFalse(game[field])

    def test_current_observations(self):
        header = (DERIVED / "dm/host/dm.h").read_text()
        names = ("OBS_MARIO_PACE_ENTRY", "OBS_MARIO_PACE_INTERVAL")
        numbers = [int(re.search(r"\b" + name + r"\s*=\s*(\d+)", header)[1]) for name in names]
        self.assertEqual(len(set(numbers)), 2)
        for value in re.findall(r"\bOBS_(?!MARIO_PACE_|MAX\b)\w+\s*=\s*(\d+)", header):
            self.assertNotIn(int(value), numbers)
        ceiling = int(re.search(r"\bOBS_MAX\s*=\s*(\d+)", header)[1])
        self.assertTrue(all(0 <= number < ceiling for number in numbers))
        for platform in ("mac", "mac-app"):
            reg = self.profile(platform)["OBS"]
            self.assertEqual(list(reg), [BID])
            self.assertEqual([x[1] for x in reg[BID]], numbers)

    def test_exact_host_slots(self):
        for platform in ("mac", "mac-app"):
            profile = self.profile(platform)
            self.assertEqual(list(profile["STUBS"]), [BID])
            for base in (0x04000000, 0x04000004):
                with self.subTest(platform=platform, base=base):
                    ctx = Buffer(base)
                    profile["STUBS"][BID](ctx)
                    self.assertEqual(len(ctx.registered), 7)
                    for name in MARKERS:
                        marker = name.encode("ascii")[::-1]
                        self.assertEqual(ctx.data.count(marker), 1, name)
                        start = ctx.data.index(marker)
                        self.assertEqual((ctx.base + start) % 8, 0, name)
                        width = 16 if name == "NT5AALLO" else 8
                        self.assertEqual(ctx.data[start+8:start+8+width], bytes(width), name)


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        DERIVED = Path(sys.argv.pop(1)).resolve()
    sys.path.insert(0, str(DERIVED / "dm/tools"))
    unittest.main()
