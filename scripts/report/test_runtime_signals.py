"""Isolated test of the actual collector. No app, real game logs or desktop capture."""
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
import zipfile


SCRIPT = Path(__file__).with_name("collect_report.sh")
HOT = ("by guest priority ≤44 410 / 45–59 1830 / ≥60 100 ms/s; top: "
       "0x11 'OptimizeChangeBanc' priority 55 986 ms/s, "
       "0x13 'ParallelDecompThread' priority 47 824 ms/s")
OPEN = "fs open [4.23s] rom:/private-level/a.zs mode=1 → image entry 1"
SHADER = "[nvn-mtl] [RED] shader 0123 is not in the shader map"
VERTEX = "[nvn-mtl] [RED] program has no vertex shader (or it is not mapped)"


class Report(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.app = self.base / "Fixture.app"
        self.logs = self.base / "logs"
        self.logs.mkdir()
        (self.app / "Contents/Resources/dm").mkdir(parents=True)
        exe = self.app / "Contents/MacOS/dmhost"
        exe.parent.mkdir()
        exe.write_bytes(b"fixture")
        exe.chmod(0o700)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "DMUpstreamCommit": "1263d565c",
            "DMCommit": "not a hash",
            "DMChain": "529eaebb2d37",
        }))
        self.env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(self.base),
                        CFFIXED_USER_HOME=str(self.base), TMPDIR=str(self.base) + "/",
                        STM_REPORT_LOGS_DIR=str(self.logs), STM_REPORT_OUT=str(self.base))

    def signals(self, data):
        # Exercise the shipped function verbatim without probing system displays.
        source = SCRIPT.read_text().split("cmd=${1:-}", 1)[0]
        result = subprocess.run(["/bin/zsh", "-c", source + "\nruntime_signals\n"],
                                env=self.env, input=data, text=True, capture_output=True,
                                timeout=10, check=True)
        self.assertEqual(result.stderr, "")
        self.assertNotIn("private-level", result.stdout)
        return {k: int(v) for k, v in (s.split("=") for s in result.stdout.split())}

    def test_counts_are_per_sample(self):
        rows = [HOT, HOT.replace("824", "413"), HOT.split(",")[0],
                SHADER, VERTEX, "[RED] command buffer error details fence=4",
                "[RED] MTLCompilerService failed", "pipeline prewarm done"]
        counts = self.signals("\n".join(rows))
        self.assertEqual(counts["thread_samples"], 3)
        self.assertEqual(counts["paired_loader_samples"], 2)
        self.assertEqual(counts["paired_loader_peak_ms_per_s"], 1810)
        for field in ("unmapped_shader", "no_vertex", "gpu_error", "compiler_service"):
            self.assertEqual(counts[field + "_lines"], 1)

    def test_clock_buckets_and_cut(self):
        rows = [OPEN, OPEN.replace("a.zs", "b.zs"), OPEN,
                "... [report: 20 MB from the middle of this log left out] ...",
                OPEN, OPEN.replace("4.23", "5.01"), OPEN.replace(".zs", ".spv")]
        counts = self.signals("\n".join(rows))
        self.assertEqual(counts["log_gap"], 1)
        self.assertEqual(counts["zs_open_lines"], 5)
        self.assertEqual(counts["max_same_zs_per_clock_second"], 2)
        self.assertEqual(counts["bucket_limited"], 0)

    def test_bounded_and_empty(self):
        rows = [OPEN.replace("a.zs", f"b{i}.zs") for i in range(4100)]
        counts = self.signals("\n".join(rows))
        self.assertEqual(counts["bucket_limited"], 1)
        self.assertEqual(counts["max_same_zs_per_clock_second"], 1)
        self.assertFalse(any(self.signals("").values()))

    @unittest.skipUnless(os.uname().sysname == "Darwin", "macOS report tools")
    def test_archive(self):
        (self.logs / "first.log").write_text("\n".join([HOT, OPEN, OPEN, VERTEX]))
        (self.logs / "second.log").write_text(SHADER)
        result = subprocess.run(["/bin/zsh", str(SCRIPT), "collect", str(self.app), "test"],
                                env=self.env, text=True, capture_output=True, check=True, timeout=60)
        file = Path(result.stdout.strip())
        self.assertEqual(file.parent, self.base)
        with zipfile.ZipFile(file) as z:
            signal = z.read(file.stem + "/runtime-signals.txt").decode()
            info = z.read(file.stem + "/report.txt").decode()
        self.assertIn("engine: 1263d565c  build: -  shader chain: 529eaebb2d37", info)
        self.assertIn("runtime-signals.txt", info)
        self.assertIn("unmapped_shader_lines=0 no_vertex_lines=1", signal)
        self.assertIn("unmapped_shader_lines=1 no_vertex_lines=0", signal)
        self.assertNotIn("private-level", signal)
        self.assertNotIn("0123", signal)


if __name__ == "__main__":
    unittest.main()
