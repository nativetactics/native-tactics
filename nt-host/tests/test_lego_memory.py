"""Run with python3 -IB test_lego_memory.py TREE [headless-log ...] on a patched engine."""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

TITLE = "010085500130A000"
LIMIT = 1 << 39  # The title's early SDK only transmits bits 0..38 for its REV2 buffers.


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_profile(tree):
    games = tree.resolve() / "dm/games"
    profile = games / TITLE / "game.tsv"
    require(profile.read_bytes() == (Path(__file__).resolve().parents[1] /
                                     "games" / TITLE / "game.tsv").read_bytes(),
            "built LEGO profile differs from the checked-in one")
    with tempfile.TemporaryDirectory() as work:
        header = Path(work) / "game.h"
        subprocess.run([sys.executable, "-IB", games / "game.py", "header", TITLE, header],
                       check=True, env={**os.environ, "DM_GAMES_DIR": str(games)})
        macros = re.findall(r"^#define DM_GAME_MEM_39BIT\s+(\d+)$", header.read_text(), re.M)
        require(macros == ["1"], "39-bit allocation disabled in LEGO host")


def verify_run(text):
    require("profile " + TITLE in text, "wrong game")
    blocks = re.findall(r"guest AS (0x[\da-f]+) \+(0x[\da-f]+)", text)
    require(len(blocks) == 1, "expected exactly one guest reservation")
    base, size = (int(value, 16) for value in blocks[0])
    require(base > 0 and size > 0 and base + size <= LIMIT, "guest block outside 39-bit range")
    require("stay below 2^39" in text, "missing 39-bit reservation confirmation")
    require("revision REV2" in text and "audren:u: first update:" in text and
            re.search(r"audren:r object \d+ command 4 .*?: success", text),
            "no successful REV2 update")
    require("CRASH sig=" not in text and "FATAL" not in text, "runtime failure")


if __name__ == "__main__":
    verify_profile(Path(sys.argv[1]))
    for filename in sys.argv[2:]:
        verify_run(Path(filename).read_text(errors="replace"))
    print("LEGO 39-bit profile OK, checked runs:", len(sys.argv) - 2)
