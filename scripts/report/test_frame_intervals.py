import unittest
from frame_intervals import summarize


class FrameIntervals(unittest.TestCase):
    def test_present(self):
        us = [0, 33000, 66001, 102001, 118667]
        rows = [f"{i}\t@presented_ms\t{(b-a)/1000:.3f}" for i, (a, b) in enumerate(zip(us, us[1:]))]
        rows += [rows[1], "0\t@frame_ms\t99", "5\t@presented_ms\t-1", "6\t@presented_ms\tNaN"]
        self.assertEqual(summarize(rows), dict(metric="@presented_ms", measured=4, above_33_ms=2, filtered_log=False))

    def test_slow_log(self):
        rows = ["[slowframe]\t3\t@frame_ms=40.0\t@presented_ms=33.000\t@prev3_max_frame_ms=44",
                "prefix [slowframe]\t4\t@frame_ms=10\t@presented_ms=33.001",
                "[slowframe]\t#\tup to frame 300\tslow=42"]
        self.assertEqual(summarize(rows + rows)["above_33_ms"], 1)
        self.assertTrue(summarize(rows)["filtered_log"])
        self.assertEqual(summarize(rows, "@frame_ms")["above_33_ms"], 1)


if __name__ == "__main__":
    unittest.main()
