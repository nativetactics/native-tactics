# In-app release updates (Sparkle)

For separate nxnative packages, see [Versioned engine kits](engine-kits.md).

Native Tactics can use Sparkle 2 to install a signed update and reopen the app.
Builds without Sparkle still check GitHub and open the download in a browser.
Homebrew users may continue to use `brew upgrade --cask native-tactics`. Do
not publish the in-app channel before the signed staging update is tested.

## Prepare the first Sparkle build

Use the [official Sparkle 2.10.1 distribution](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1).
The SHA-256 of `Sparkle-2.10.1.tar.xz` is
`1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27`.
Verify the archive before unpacking or using the tools. Keep it outside the checkout.
The macOS deployment floor for this app remains 14.

On the authorized release Mac, create a **dedicated** production key in its
Keychain using `bin/generate_keys --account native-tactics-production`.
Use the emitted public key in the build. Back up the private key securely outside
the checkout using an owner-controlled encrypted backup to preserve update continuity. Never commit or publish the private key
or reuse a preview key. Losing the private signing key for the current ad-hoc
distribution can require a new manual installation to establish trust again.

The committed `scripts/sparkle-release.env` supplies the public key and URL for stable release builds. Example for a clean, committed release checkout:

```sh
export NT_SPARKLE_DIST=/absolute/path/to/verified/sparkle-dist
export NT_APP_VERSION='<next numeric release version>'
NATIVETACTICS_RELEASE_BUILD=1 bash scripts/package_app.sh
```

Sparkle builds use the release version itself as the build number. Do not compare
it to the old date-based build numbers or publish two different Sparkle binaries
with the same release version. The first Sparkle release is installed the old
way. All subsequent stable release builds should carry the same feed and public
key. The current build is ad-hoc signed; Apple Developer ID signing and
notarization are separate from Sparkle's signed update channel.

## Prepare the feed and assets

Use a fresh private staging directory. Add the normal update ZIP for this release,
containing only its signed `.app`, and the exact ZIP published for the previous
Sparkle release, if any. Retain at most the previous source ZIP privately when
pruning public releases; do not retain extra installed copies. Do not rebuild an
old archive from sources for the delta. Its application must match installed
copies exactly.

```sh
"$NT_SPARKLE_DIST/bin/generate_appcast" --account native-tactics-production \
  --maximum-versions 1 --maximum-deltas 1 \
  --download-url-prefix "https://github.com/nativetactics/native-tactics/releases/download/v${NT_APP_VERSION}/" \
  --embed-release-notes -o /absolute/path/to/staging/appcast.xml /absolute/path/to/staging
```

Inspect the generated feed before publishing. The sole update item should refer to
the new immutable release tag and signed full ZIP. When a delta is present, its
source version must match the previous release and it should be smaller than the
full package. Upload the ZIP and every delta referenced by the new item to the
new tag first, verify the URLs, then publish the **unchanged signed** appcast at
the configured HTTPS URL. Do not upload the staging directory or `old_updates/`.
Do not edit the XML after it is signed. Remove previous public releases only after
the new feed and assets are reachable. A missing or inapplicable delta falls back
to the full archive without opening a browser.

Before promotion, test from a scratch install using a separate HTTPS feed and
disposable key: check via Settings → Updates, install and reopen, compare the
resulting build and signature, confirm a tampered archive is rejected, and
confirm fallback to the full ZIP. Test one earlier version without a delta as
well. No games, saves, or cloud accounts are needed.
