#!/usr/bin/env python3
"""Offline author-side tests. All release signatures here use temporary test keys."""
import base64
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("engine_kit.py")
spec = importlib.util.spec_from_file_location('engine_kit', SCRIPT)
kit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kit)


class KitTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_inventory_covers_outputs_and_payloads(self):
        stage = self.root / "stage"
        layer = stage / "nt-host"
        layer.mkdir(parents=True)
        dest = self.root / "derived-nxnative"
        dest.mkdir()
        (dest / "generated.py").write_text("1")
        (layer / "helper").write_text("A")
        h1 = kit.write_inventory(self.root, stage)
        self.assertEqual(h1, kit.write_inventory(self.root, stage))
        (dest / "generated.py").write_text("2")
        h2 = kit.write_inventory(self.root, stage)
        self.assertNotEqual(h1, h2)
        (layer / "helper").write_text("B")
        self.assertNotEqual(h2, kit.write_inventory(self.root, stage))
        (dest / "link").symlink_to("generated.py")
        with self.assertRaises(ValueError):
            kit.write_inventory(self.root, stage)

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS CryptoKit")
    def test_signature_is_checked_before_writing(self):
        archive = self.root / "engine-42.zip"
        archive.write_bytes(b"fixture")
        payload = self.root / "payload.json"
        payload.write_text(json.dumps(dict(scope=kit.SCOPE, sequence=42, archiveBytes=7,
                                           archiveSHA256=kit.sha(archive))) + "\n")
        source = self.root / 'fixture.swift'
        source.write_text("""
import Foundation
import CryptoKit
let key = Curve25519.Signing.PrivateKey()
let message = FileHandle.standardInput.readDataToEndOfFile()
let sig = try key.signature(for: message)
print(key.publicKey.rawRepresentation.base64EncodedString())
print(sig.base64EncodedString())
""")
        public, signature = subprocess.check_output(
            ["/usr/bin/xcrun", "swift", str(source)], input=payload.read_bytes(), timeout=120
        ).decode().splitlines()
        config = self.root / "scripts/sparkle-release.env"
        config.parent.mkdir()
        config.write_text("export NT_SPARKLE_PUBLIC_KEY='" + public + "'\n")
        sigfile = self.root / "sig"
        sigfile.write_text(signature + "\n")
        args = SimpleNamespace(payload=payload, signature=sigfile, out=self.root / "stable.json")
        with patch.object(kit, "PROJECT", self.root):
            kit.envelope(args)
            result = json.loads(args.out.read_text())
            self.assertEqual(base64.b64decode(result["payload"]), payload.read_bytes())
            self.assertEqual(result["signature"], signature)
            args.out = self.root / "wrong.json"
            payload.write_text(payload.read_text().rstrip())
            with self.assertRaisesRegex(ValueError, "signature"):
                kit.envelope(args)
            self.assertFalse(args.out.exists())
            archive.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "archive"):
                kit.envelope(args)
            self.assertFalse(args.out.exists())


if __name__ == "__main__":
    unittest.main()
