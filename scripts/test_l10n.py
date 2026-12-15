import contextlib
import io
import unittest
from unittest.mock import patch

import l10n


class CatalogTests(unittest.TestCase):
    def run_check(self, values, source="en"):
        calls = [dict(en="Start", ru="Старт", interpolated=False, file="Example.swift", line=4)]
        locs = {k: {"stringUnit": {"state": "translated", "value": v}} for k, v in values.items()}
        catalog = {"sourceLanguage": source, "strings": {"Start": {"localizations": locs}}}
        output = io.StringIO()
        with patch.object(l10n, "load_catalog", return_value=catalog), \
                patch.object(l10n, "extract_all", return_value=calls), \
                contextlib.redirect_stderr(output), contextlib.redirect_stdout(output):
            code = l10n.cmd_check(True)
        return code, output.getvalue()

    def test_missing_shipped_translation_names_locale_and_key(self):
        for removed, remain in [("en", {"ru": "Старт"}), ("ru", {"en": "Start"})]:
            with self.subTest(locale=removed):
                code, text = self.run_check(remain)
                self.assertEqual(code, 1)
                self.assertIn(f"missing '{removed}' for 'Start'", text)

    def test_source_value_and_language(self):
        self.assertIn("source drift", self.run_check({"en": "Old", "ru": "Старт"})[1])
        self.assertIn("source language", self.run_check({"en": "Start", "ru": "Старт"}, "ru")[1])

    def test_valid_catalog_with_extra_locale(self):
        self.assertEqual(self.run_check({"en": "Start", "ru": "Старт", "fr": "Démarrer"})[0], 0)


if __name__ == "__main__":
    unittest.main()
