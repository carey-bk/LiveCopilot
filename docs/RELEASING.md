# Packaging and publishing LiveCopilot

The public source repository is `carey-bk/LiveCopilot`. Preserve the upstream Stealth history and MIT license. Release assets belong in GitHub Releases; `dist/` is ignored by Git. No runtime data or credentials are copied into the app or disk image.

## Public version and internal build

Edit **only `StealthApp/Version.xcconfig` → `MARKETING_VERSION`** for the next public version. From 2.11 on, use two numeric components with one decimal point (`2.11`, not `2.11.0`): major for architectural changes, minor for every other release, including fixes. XcodeGen applies this file to Debug and Release; `Info.plist` substitutes that value into `CFBundleShortVersionString`. Application UI reads the metadata and displays `vMAJOR.MINOR`. Earlier tags such as `v2.2.10` still parse and compare correctly; `2.11` sorts after `2.10.0`. Sparkle compares the internal build below, not this string.

`CURRENT_PROJECT_VERSION` remains an independent development build. Distribution signing assigns a monotonically increasing UTC build to `CFBundleVersion`. Builds appear only in diagnostics and release manifests, and retain Sparkle compatibility with older clients. Never replace them with a lower counter or change a published release to disguise a rebuild. A new public release needs a new public version; the new client deliberately does not notify users about another build of the same public version.

From the repository root:

```bash
RELEASE_VERSION="$(python3 StealthApp/scripts/release-version.py)"
RELEASE_TAG="$(python3 StealthApp/scripts/release-version.py --tag)"
python3 StealthApp/scripts/release-version.py --check-tag "$RELEASE_TAG" \
  --check-app /absolute/path/to/validated/LiveCopilot.app
```

Use `$RELEASE_TAG` for the GitHub Release tag and the versioned Hong Kong directory; use `$RELEASE_VERSION` in the DMG name. Signing rejects a stale application version, packaging validates the app against the same source, and finalization rejects a mismatched DMG filename. Release metadata in `site/download.json`, download pages and the signed feed is a snapshot of the **published** artifact, not another source for the next build. Change it only when publishing the matching artifact. Keep existing tags, release assets and historical notes unchanged.

## Fine-tuned Laya packaging gate

The release app contains only Laya code, immutable download pins and the small acceptance receipt. **Never bundle `LayaRuntime/ResponseModel/` or other large model weights.** Users explicitly download the accepted model through onboarding or Services. The installer checks every file, prepares an isolated version and switches the current installation atomically; an older runtime ID is not reported as the current model.

`build.sh` and `package-dmg.sh` run `prepare-response-model.py --distribution-only`. This validates the pinned ModelScope revision, accepted file sizes/hashes and runtime compatibility, and rejects bundled weights or unexpectedly large Laya resources. A clean checkout can build the small installer without downloading Laya. For isolated download verification only, use `prepare-response-model.py --resource-dir /tmp/laya-validation`; this is not a packaging input. See [model release readiness](MODEL_RELEASE_READINESS.md).

## Developer ID release (1.4.1 and later)

The maintainer needs an installed **Developer ID Application** certificate and its private key. Keep the private key in Keychain. `setup-signing.sh` now only lists identities; it no longer creates or trusts a self-signed root or changes key ACLs. Unsigned/ad-hoc Debug builds remain separate from distribution builds.

Apple references: [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), [custom workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow).

### One-time notarization authentication

Create an App-specific password at `account.apple.com`, then run this in your own local terminal, replacing the email and team. Omit `--password` so the password is entered at a hidden prompt and never becomes shell history or a process argument:

```bash
xcrun notarytool store-credentials "LiveCopilot-Notary" \
  --apple-id "YOUR_APPLE_ACCOUNT_EMAIL" --team-id "YOUR_TEAM_ID"
```

Do not commit or print passwords, signing private keys, `.p12` exports, or App Store Connect `.p8` keys. A notarytool Keychain profile is distinct from the runtime AI service credentials.

### Build, sign, and notarize the app

Finish checks and commit the release sources. Use a clean checkout (or a clean detached worktree for packaging when the main workspace has private, untracked files).

```bash
./StealthApp/scripts/build.sh
python3 StealthApp/scripts/sign-distribution.py \
  StealthApp/build/Build/Products/Release/LiveCopilot.app \
  --output /tmp/LiveCopilot-Release.app --identity "YOUR_DEVELOPER_ID_CERTIFICATE_SHA1"
ditto -c -k --keepParent /tmp/LiveCopilot-Release.app /tmp/LiveCopilot-Release.zip
xcrun notarytool submit /tmp/LiveCopilot-Release.zip \
  --keychain-profile LiveCopilot-Notary --output-format json
```

Record the returned submission ID. Use `notarytool info ID --keychain-profile LiveCopilot-Notary` or a bounded `notarytool wait ID --keychain-profile LiveCopilot-Notary --timeout 60s`; do not resubmit a pending upload. Retrieve the log with `notarytool log ID --keychain-profile LiveCopilot-Notary LOG.json`. Continue only after **Accepted** with no unresolved issues.

```bash
xcrun stapler staple /tmp/LiveCopilot-Release.app
xcrun stapler validate /tmp/LiveCopilot-Release.app
spctl --assess --type execute --verbose=2 /tmp/LiveCopilot-Release.app
```

The signing script copies to a new staging path, assigns a UTC build, and signs each dylib, framework, inference executable, then the application, from the inside out. Every arm64/x86_64 slice must have the same Developer ID team, secure timestamp and hardened runtime. No `get-task-allow`, disabled library validation, JIT or unsigned-memory exception is introduced. It never exports the signing key or installs the app. Run local model smoke checks using this **signed** inference executable to check library loading under the hardened runtime.

### Package and notarize the DMG

Preserve that exact stapled app; do not re-sign it after acceptance.

```bash
./StealthApp/scripts/package-dmg.sh \
  --app /tmp/LiveCopilot-Release.app --app-source-ref COMMIT \
  --sign-identity "YOUR_DEVELOPER_ID_CERTIFICATE_SHA1" --output /tmp/release
xcrun notarytool submit /tmp/release/LiveCopilot-VERSION-macOS-universal.dmg \
  --keychain-profile LiveCopilot-Notary --output-format json
```

Wait for the DMG's own **Accepted** result and inspect its log. Then:

```bash
xcrun stapler staple /tmp/release/LiveCopilot-VERSION-macOS-universal.dmg
./StealthApp/scripts/finalize-release.sh /tmp/release/LiveCopilot-VERSION-macOS-universal.dmg
```

The DMG contains the stapled app, an Applications shortcut, bilingual instructions, MIT license and manifest. Packaging records the caller-supplied app source commit, release commit, executable hash, version/build, architectures and signing team; it rejects changed app inputs. This is provenance, not a reproducible-build attestation. Finalization checks signature, ticket, Gatekeeper and disk image integrity, then regenerates checksums **after stapling**, which changes DMG bytes.

The package script installs hash-pinned `dmgbuild` dependencies into `StealthApp/build/dmg-tools`, draws 1x/2x backgrounds with AppKit, and writes Finder metadata without automating Finder or changing global preferences. `scripts/dmg/settings.py` places Applications on the left and the app on the right. Finder uses a folder-wide icon size; supplementary text files have transparent padded custom icons so they appear smaller. Do not strip their resource forks when packaging. The window has room for Finder's status/path bars, which some macOS versions retain despite volume preferences. Visually inspect the mounted image before notarizing it.

### Validate and publish

- Mount the final DMG read-only without launching its production-ID app. Check both the mounted and copied-out app with `codesign`, `stapler` and `spctl`; compare the executable hash with the signed input.
- Review source/history for private files. Publish the matching source/tag and create a draft GitHub Release. Upload the final DMG, manifest and checksums; download and verify all uploaded files before publishing.
- Retain older release assets. Versions through 1.4.0 are historical ad-hoc builds; do not relabel or silently replace them as notarized.
- Install only the final validated bundle at the canonical location after tests. Do not launch production-ID staging copies afterward.

## Local updates and stale permissions (V1.3.0)

For updates on the development Mac, finish validation and sign **one** staging app, quit the installed application, then use:

```bash
python3 StealthApp/scripts/install-local.py /absolute/path/to/validated/LiveCopilot.app --dry-run
python3 StealthApp/scripts/install-local.py /absolute/path/to/validated/LiveCopilot.app
```

The default target is `~/Applications/LiveCopilot.app`. When the existing app is in `/Applications`, pass `--target /Applications/LiveCopilot.app` to both commands to replace it in place instead of creating a second installation. Only these two canonical paths are accepted. The installer verifies the bundle identity/signature, archives each old `LiveCopilot.app.previous.*` and the installed version to verified `.tar.gz` files under `~/Library/Application Support/LiveCopilot/Backups/Applications`, unregisters those loose backups, and registers the canonical app. The backups preserve file bytes and symlinks; restore a selected archive outside Applications before installing it. Never leave a renamed, same-ID application bundle beside the live app again.

If the designated requirement changes, it resets only `ScreenCapture` for `com.livecopilot.app`, once after installation. `--repair-permissions` forces this repair for an already stale grant. It never changes Keychain ACLs, resets other applications, edits TCC databases or grants permission itself. A same-signature reinstall does not reset grants. The receipt `latest-install.json` records version/build, executable SHA-256 and archive paths, without credentials.

After installation, the user requests access in General → System audio permission and allows the canonical LiveCopilot in macOS Privacy Settings, following any quit/reopen request. In 1.3.1, startup and service switching never prompt for Keychain access. The transition from an ad-hoc build to Developer ID can show a saved credential as needing authorization; the user explicitly clicks the authorization button to access/import it. Keys saved by the app persist in the app-managed Keychain namespace. Subsequent releases preserve the Developer ID team and bundle ID. Stable signing supports identity continuity, but does not bypass Keychain or TCC policy; renewed user authorization may still be required after migration or system policy changes.


### Keep development identity separate

Debug uses `com.livecopilot.development`; Release uses `com.livecopilot.app`. The prior shared bundle ID let a post-install Xcode test run register its Debug signature as the apparent production application, so a user could enable the right-looking permission switch for the wrong binary. Confirm the built Debug plist retains its distinct ID. Run validation **before** the final local install, then register the canonical app last. The installer unregisters known same-production-ID copies under build/dist/staging without deleting them; it leaves the separate development app alone. Do not run production-ID preview/test bundles after final installation.

## Bilingual website

`site/` contains Chinese and English content and a shared template. Build with
`python3 StealthApp/scripts/build-site.py`; serve `_site/` to check both desktop
and mobile layouts, language links and all three example buttons.

Enable GitHub Pages with GitHub Actions as its build source. The pinned
`.github/workflows/pages.yml` builds and deploys `_site/` from `main`; it can also
be dispatched manually. Publish the matching release assets before announcing
the download link. Verify `/LiveCopilot/` and `/LiveCopilot/en/` after deployment.
Only public product content belongs in `site/`; never include user recordings,
keys, local data, or screenshots of private conversations.

## Sparkle updates (2.1.0 and later)

`prepare-sparkle.sh` downloads the official Sparkle 2.10.0 binary distribution and verifies its pinned SHA-256 before extraction. The app embeds that framework. Signing includes its updater, downloader/installer XPC services and Autoupdate helper, inside out, before signing the framework and application. The release inventory now contains ten universal Mach-O binaries.

When changing the pinned Sparkle version, recheck the callback order the mirror retry relies on (`AppUpdateController.defersErrorToMirrorRetry`): `showUpdaterError`, then `dismissUpdateInstallation`, then `updater(_:didAbortWithError:)`. It was verified against 2.10.0; if an abort could be skipped, a failed download would stay at "downloading" until the user cancels.

The public Ed25519 key is in `Resources/Info.plist`. The private key stays in the maintainer's login Keychain under Sparkle account `LiveCopilot`; never export it or commit it. Initial key generation uses `build/SparkleTools/bin/generate_keys --account LiveCopilot` only once. Do not regenerate the key for each release: older clients trust the existing public key.

The release feed is `https://carey-bk.github.io/LiveCopilot/updates/appcast.xml`. Automatic checking defaults on for fresh 2.2 installations (2.1 defaulted off); existing saved preferences are retained. Automatic installation is disabled, system profiling is disabled, signed feeds are required, and package verification runs before extraction. Debug/mock/preview builds do not check this feed. A Debug-only QA bundle may use a loopback feed with its own identity and isolated preview data.

Starting in 2.3, one `AppUpdateController` drives the settings-window banner, persistent menu marker and General → Software Update. Sparkle's custom user driver embeds its flow in those controls. It uses the normal startup schedule and a six-hour interval, retaining a seven-day metadata cache. Cached metadata can show availability but cannot authorize a download: an explicit download rechecks the signed feed. Background failures do not open windows. Snoozing hides the banner for the process session without clearing the menu marker.

The public-version gate compares numeric major/minor/patch components, accepts historical `v` prefixes and two-part versions, and excludes prereleases. Same or older public versions never notify or downgrade. Sparkle still enforces its build, OS and signature checks; a newer public version that cannot pass the installation checks offers the official GitHub Release page instead. Active listening, transitions, answer generation, indexing or model preparation suppress the banner and block checks/restarts. Returning to idle never installs automatically. The floating answer panel contains no update UI.

After both the app and DMG are notarized, stapled, and finalized, place the final DMG and a matching HTML fragment with release notes in a dedicated update staging directory. Do not re-sign or re-staple the DMG after generating its update signature.

### Delta updates (2.11 and later)

Sparkle installs from a small binary delta when the user's installed version has one, and falls back to the full DMG when it does not or the delta fails to apply. The bundled Arctic and Laya models rarely change, so a delta is a few MB instead of the full ~540 MB DMG (2.10.0 → 2.11: 3.4 MB), which keeps update traffic on the Hong Kong bucket small. New downloads still use the full DMG.

- Put the **previous** release's final DMG in the staging directory next to the new one (reusing the preceding feed's staging directory does this). It must be byte-identical to the published file: check its SHA-256 against the previous `site/download.json` before generating. `generate_appcast` builds a delta from each older DMG present, up to `--maximum-deltas`, and names it `LiveCopilotNEWBUILD-OLDBUILD.delta`.
- Before uploading, verify each delta with `python3 StealthApp/scripts/verify-delta.py OLD.dmg NEW.dmg FILE.delta`. It applies the delta to the old app and requires an exact, signed, notarized copy of the new app.
- Upload the `.delta` files to the **same** release location as the new DMG (2.11: the GitHub Release `vVERSION`; earlier: the versioned OSS directory) (the feed's `--download-url-prefix`), verify their SHA-256 and anonymous download, and only then deploy the feed. A delta listed in the feed but missing there only costs a failed attempt before the full download, but do not rely on that.
- `generate_appcast` rewrites the enclosure URL of **every** item whose archive is in the staging directory, including the previous release kept there for the delta, to the new `--download-url-prefix` (`--versions` does not prevent this). Afterwards, restore that older item's published URL in `appcast.xml`, re-sign the whole feed with `sign_update --account LiveCopilot appcast.xml`, and check it with `--verify`. Item signatures cover the archive bytes, not the URL, so they stay valid; check each with `sign_update --verify FILE SIGNATURE`.

```bash
StealthApp/build/SparkleTools/bin/generate_appcast \
  --account LiveCopilot --maximum-deltas 3 --delta-compression lzma \
  --download-url-prefix https://github.com/carey-bk/LiveCopilot/releases/download/vVERSION/ \
  --link https://carey-bk.github.io/LiveCopilot/ --embed-release-notes \
  /absolute/path/to/update-staging
StealthApp/build/SparkleTools/bin/sign_update --account LiveCopilot --verify \
  /absolute/path/to/update-staging/appcast.xml
mkdir -p site/updates
cp /absolute/path/to/update-staging/appcast.xml site/updates/appcast.xml
python3 StealthApp/scripts/build-site.py
cmp site/updates/appcast.xml _site/updates/appcast.xml
```

### Hong Kong mirror feed (2.12 and later)

From 2.12 the app reads the GitHub Pages feed first. If it does not answer within 5 s, or a check or download from GitHub fails with a network error, the app switches to `https://livecopilot-downloads-hk.oss-cn-hongkong.aliyuncs.com/updates/appcast.xml` for 24 hours and retries once. Clients up to 2.11 only know the GitHub Pages feed.

After the GitHub feed is generated and verified:

```bash
python3 StealthApp/scripts/mirror-feed.py site/updates/appcast.xml /absolute/path/to/mirror-appcast.xml --version VERSION
```

It moves the new version's DMG and delta URLs to `releases/vVERSION/` on OSS, re-signs the whole feed and verifies it. Upload the DMG and every `.delta` to OSS `releases/vVERSION/` and check their SHA-256 and anonymous download first, then upload the mirror feed as `updates/appcast.xml`. Test the fallback with `prepare-updater-qa.py --mirror`, which points the QA app's primary feed at an unused port.

Keep the signed appcast bytes unchanged: formatting, templating, or newline conversion invalidates the signature. `build-site.py` copies the feed as bytes. Never hand-edit a signed feed without re-signing it with `sign_update` (see the URL correction above). On later releases reuse the preceding feed in staging so that compatible older releases can be retained where needed.

Publish the matching GitHub Release and verify its assets first. Mirror the identical finalized DMG to Hong Kong OSS, verify its SHA-256 and anonymous download, then generate the signed feed using that versioned OSS URL and deploy the website/feed. Keep GitHub Releases as the manual download fallback. The feed itself remains on GitHub Pages; no IP routing is involved. Check the live feed bytes and download hash, then exercise Check for Updates in the canonical installed release. A source push or local signed feed alone does not establish working public updates. Versions before 2.1 lack Sparkle and require one manual upgrade.

For an isolated end-to-end check, build Debug, run `python3 StealthApp/scripts/prepare-updater-qa.py`, serve its `build/updater-qa/server` on `127.0.0.1:18746`, and open only the staged QA app. Verify discovery, download, installation, and relaunch from build 100 to 101 without recording, paid API calls, or changing production data. Preserve QA evidence before using a fresh staging directory.

The fixture uses public versions 2.2.0 → 2.2.1 and an independent QA bundle identity. To run its XCTest integration, pass `LIVECOPILOT_UPDATE_FIXTURE=/absolute/path/to/fixture` while the loopback server is running. Run that test before updating the fixture's installed app. Use `prepare-updater-qa.py --output /new/fixture/path` for another run; existing evidence is never overwritten.
