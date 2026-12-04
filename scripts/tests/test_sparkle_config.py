import base64
import runpy
import unittest
from pathlib import Path

configuration = runpy.run_path(
    str(Path(__file__).resolve().parents[1] / "sparkle_config.py")
)["configuration"]


class SparkleConfigurationTests(unittest.TestCase):
    feed = "https://example.com/nativetactics/appcast.xml"
    key = base64.b64encode(bytes(range(32))).decode("ascii")

    def test_signed_non_automatic_install(self):
        config = configuration("0.4.22", self.feed, self.key)
        self.assertEqual(config["CFBundleVersion"], "0.4.22")
        self.assertEqual(config["SUFeedURL"], self.feed)
        self.assertEqual(config["SUPublicEDKey"], self.key)
        self.assertTrue(config["SURequireSignedFeed"])
        self.assertTrue(config["SUVerifyUpdateBeforeExtraction"])
        self.assertFalse(config["SUAllowsAutomaticUpdates"])

    def test_rejects_non_release_versions(self):
        for version in ("v0.4.22", "0.4", "0.4.22-beta", "20261204.57", "0.04.1"):
            with self.subTest(version=version), self.assertRaises(ValueError):
                configuration(version, self.feed, self.key)

    def test_requires_https_feed_url_without_credentials(self):
        for url in (
            "http://example.com/appcast.xml", "https:///appcast.xml",
            "https://user@example.com/appcast.xml", self.feed + "?mode=debug",
            self.feed + "#fragment", "https://example.com/updates",
        ):
            with self.subTest(url=url), self.assertRaises(ValueError):
                configuration("0.4.22", url, self.key)

    def test_rejects_wrong_key(self):
        for key in ("not-base64", base64.b64encode(bytes(31)).decode("ascii")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                configuration("0.4.22", self.feed, key)


if __name__ == "__main__":
    unittest.main()
