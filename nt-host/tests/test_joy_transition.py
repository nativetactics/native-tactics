"""Check real host HID reads on synthetic Joy-Con 2 reports. Pass the overlaid tree on the command line."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def run(tree):
    host = tree.resolve() / "dm/host"
    game = "010085500130A000"
    # Use the same host state and clock fixture as test_pad_replay.c.
    replay = (HERE / "test_pad_replay.c").read_text()
    assert replay.count("int main(void) {") == 1
    driver = replay.replace("int main(void) {", "static int replay_driver(void) {")
    with tempfile.TemporaryDirectory(prefix="nt-joy-style-") as name:
        work = Path(name)
        (work / "test.c").write_text(driver + "\n" + (HERE / "test_joy_transition.c.in").read_text())
        env = dict(PATH="/usr/bin:/bin", HOME=name, CFFIXED_USER_HOME=name, TMPDIR=name + "/",
                   CLANG_MODULE_CACHE_PATH=str(work / "modules"))
        if os.getenv("DEVELOPER_DIR"):
            env["DEVELOPER_DIR"] = os.environ["DEVELOPER_DIR"]
        flags = ["-O1", "-Wall", "-Werror", "-Wno-unused-function", "-fsanitize=address,undefined",
                 "-fno-sanitize-recover=all", "-I", host, "-I", host / "tests", "-I", host / "gen" / game,
                 "-I", host.parent / "games" / game]
        subprocess.run(["clang", *flags, "test.c", host / "hle_haptics.c", host / "hle_bigstack.c",
                        "-o", "test"], cwd=work, env=env, check=True, timeout=90)
        for mode in ("transition", "solo", "replay", "upstream"):
            subprocess.run([work / "test", mode], cwd=work, env=env, check=True, timeout=30)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tree", type=Path)
    run(parser.parse_args().tree)
