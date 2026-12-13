"""Keep the advertised LEGO PC modules in sync with the runtime selector."""

import ast
from pathlib import Path
import re
import unittest


HOST = Path(__file__).resolve().parents[1]


class LegoPcDigestSync(unittest.TestCase):
    def test_packer_settings_and_runtime_accept_the_same_pc_digests(self):
        profile = ast.parse((HOST / "games/010085500130A000/patches.py").read_text())
        values = {node.targets[0].id: node.value for node in profile.body
                  if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)}
        advertised = [ast.literal_eval(values[item.id] if isinstance(item, ast.Name) else item)
                      for item in values["MAC_PC_SETTINGS_DIGESTS"].elts]
        header = (HOST / "headers/nt_lego_ps.h").read_text()
        table = header.split("nt_lego_mac_pc_digests[][CC_SHA256_DIGEST_LENGTH] = {", 1)[1].split("};", 1)[0]
        accepted = [bytes(int(value, 16) for value in re.findall(r"0x([0-9a-f]{2})\b", row)).hex()
                    for row in re.findall(r"\{([^{}]*)\}", table)]
        self.assertIn(ast.literal_eval(values["MAC_PC_MAIN_SHA"]), advertised)
        self.assertNotIn(ast.literal_eval(values["STOCK_MAIN_SHA"]), advertised)
        self.assertEqual(len(advertised), len(set(advertised)))
        self.assertCountEqual(advertised, accepted)


if __name__ == "__main__":
    unittest.main()
