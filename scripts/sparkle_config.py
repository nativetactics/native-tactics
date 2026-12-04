"""Validate and embed the opt-in Native Tactics Sparkle feed configuration."""
import argparse
import base64
import os
import plistlib
import re
from pathlib import Path
from urllib.parse import urlsplit


def configuration(version, feed, key):
    # Sparkle compares CFBundleVersion; use monotonically increasing release
    # numbers for Sparkle builds from the very first such release.
    if not re.fullmatch(r"[1-9][0-9]{0,3}\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)|0\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)", version):
        raise ValueError("use a numeric macOS release version such as 0.4.22")
    url = urlsplit(feed)
    if (url.scheme != "https" or not url.hostname or url.username is not None
            or url.password is not None or not url.path.endswith(".xml")
            or url.query or url.fragment or any(c.isspace() or c in "\\<>" for c in feed)):
        raise ValueError("feed must be an HTTPS XML URL without credentials, query, or fragment")
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("the Sparkle Ed25519 public key must decode to 32 bytes")
    return {
        "CFBundleVersion": version,
        "SUFeedURL": feed,
        "SUPublicEDKey": key,
        "SUVerifyUpdateBeforeExtraction": True,
        "SURequireSignedFeed": True,
        "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": False,
        "SUAllowsAutomaticUpdates": False,
        "SUScheduledCheckInterval": 21600,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("validate", "configure"))
    parser.add_argument("version")
    parser.add_argument("plist", type=Path, nargs="?")
    args = parser.parse_args()
    try:
        values = configuration(args.version, os.environ["NT_SPARKLE_FEED_URL"],
                               os.environ["NT_SPARKLE_PUBLIC_KEY"])
        if args.action == "configure":
            if args.plist is None:
                parser.error("configure requires a plist path")
            data = plistlib.loads(args.plist.read_bytes())
            data.update(values)
            args.plist.write_bytes(plistlib.dumps(data))
    except (ValueError, KeyError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
