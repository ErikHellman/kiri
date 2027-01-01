# Releasing Kiri

A release is a disk image on GitHub plus an update feed for the copies of Kiri that are already installed. The usual way is [Releasing from GitHub](#releasing-from-github): merge the release notes, then push a version tag.

macOS opens a downloaded app without a warning only if the app and the disk image are signed with a **Developer ID** and **notarized** by Apple. Without this, macOS says "Apple could not verify Kiri is free of malware". The user must then open System Settings ▸ Privacy & Security to start the app.

- [One-time setup](#one-time-setup) for a release from your Mac
- [Making a release on your Mac](#making-a-release-on-your-mac)
- [Without the setup](#without-the-setup)
- [Releasing from GitHub](#releasing-from-github)
- [Protection](#protection)
- [Release notes](#release-notes)
- [Updates](#updates)
- [Crash reports](#crash-reports)

## One-time setup

Do this once for each Mac.

1. **Join the Apple Developer Program** (paid, each year): <https://developer.apple.com/programs/>. Your **team ID** is in Membership details at <https://developer.apple.com/account>.
2. **Make a Developer ID Application certificate.** Do not use "Apple Distribution", which is for the App Store. In Xcode: Settings ▸ Accounts ▸ your team ▸ Manage Certificates… ▸ + ▸ Developer ID Application. The certificate and its private key go into your login keychain. Export them as a .p12 file for a backup (Keychain Access ▸ export). If you lose the key, you need a new certificate.

   To check the certificate:
   ```sh
   security find-identity -v -p codesigning
   # 1) ABC123… "Developer ID Application: Your Name (TEAMID1234)"
   ```
3. **Save the credentials for the notary service** as a keychain profile. Then no password is in a script or in the repository. There are two ways:

   With an app-specific password (make one at <https://account.apple.com> ▸ Sign-In and Security ▸ App-Specific Passwords):
   ```sh
   xcrun notarytool store-credentials kiri-notary \
       --apple-id you@example.com --team-id TEAMID1234
   # asks for the app-specific password
   ```
   With an App Store Connect API key (Users and Access ▸ Integrations ▸ Team Keys, role Developer). This is better for CI:
   ```sh
   xcrun notarytool store-credentials kiri-notary \
       --key AuthKey_XXXXXXXXXX.p8 --key-id XXXXXXXXXX --issuer xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   ```

## Making a release on your Mac

1. Write the release notes in `docs/release-notes/<version>.md` and commit them. See [Release notes](#release-notes). Do this before the build, because the app contains the notes for its What's new notice.
2. Set the version in `App/project.yml`: `MARKETING_VERSION`, and a higher `CURRENT_PROJECT_VERSION`.
3. Build, sign, notarize and staple:
   ```sh
   export SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID1234)"
   export NOTARY_PROFILE=kiri-notary
   scripts/dmg.sh --build
   ```
   The script does these steps:
   - It builds the app for the architecture of this Mac. For a public download, set `ARCH="arm64 x86_64"` to make a universal app.
   - It signs the app with the hardened runtime and a secure timestamp. Then it notarizes and staples the app.
   - It packs `build/Kiri-<version>.dmg`, and signs, notarizes and staples it.
   - It asks Gatekeeper (`spctl`) to accept both.

   Each notarization usually takes a few minutes. If Apple refuses one, the script prints Apple's log and stops.
4. Upload `build/Kiri-<version>.dmg`. You can also publish its SHA-256: `shasum -a 256 build/Kiri-*.dmg`.

To check a copy in the same way as the Mac of a user:

```sh
xattr -w com.apple.quarantine "0081;$(printf %x $(date +%s));Safari;" Kiri-0.1.0.dmg
spctl --assess --type open --context context:primary-signature -v Kiri-0.1.0.dmg
# Kiri-0.1.0.dmg: accepted  source=Notarized Developer ID
```

## Without the setup

Without `SIGN_IDENTITY`, `scripts/dmg.sh` makes a disk image with an ad-hoc signature. This is sufficient for your own Mac, or for a person who knows how to right-click ▸ Open. Do not use it for a public download. If you set a notary profile without an identity, the script stops with a message.

For CI without a keychain profile, there are two other ways to give the notary credentials. Keep them in the secrets of the CI, never in the repository.

- `NOTARY_KEY` (path to the .p8 file), `NOTARY_KEY_ID` and `NOTARY_ISSUER`
- `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD`

## Releasing from GitHub

A version tag starts `.github/workflows/release.yml`, which makes the release.

1. **Write the release notes** in `docs/release-notes/<version>.md`, for all changes since the previous release. See [Release notes](#release-notes).
2. **Merge them to `main`** with a pull request. This merge is also the new commit that each release needs. See [Updates](#updates).
3. **Tag the merged commit on `origin/main`**, not the commit on your branch. Then push the tag:
   ```sh
   git fetch origin main --tags
   scripts/check-release-tag.sh v0.3.2 origin/main   # the first check of the workflow
   git tag -a v0.3.2 -m "Kiri 0.3.2" origin/main
   git push origin v0.3.2
   ```
4. **Approve the release** when the app is built. Open the run in [Actions](https://github.com/ErikHellman/kiri/actions/workflows/release.yml) ▸ **Review deployments** ▸ `release` ▸ **Approve and deploy**. You can also use GitHub Mobile. Without an approval, the workflow signs and publishes nothing, and the run expires after 30 days.

You do not have to change a version in `App/project.yml`. The tag sets the version.

### The checks of the tag

The workflow runs `scripts/check-release-tag.sh` before it builds or signs. The tag must pass all these checks:

- The tag is `vMAJOR.MINOR.PATCH` with three plain numbers. `v0.3.2` is correct. `v0.3`, `v0.03.2` and `v0.3.2-beta` are not.
- Its commit is on `main`.
- Its version is higher than the version of all other tags.
- The commit of the last version is behind it on `main`, with at least one commit between them. Thus the build number always increases. The build number is the number of commits, and Sparkle compares it.
- Its commit has the release notes, `docs/release-notes/<version>.md`.

Then `scripts/release-notes.sh` reads the notes from the tagged commit. The workflow stops if the file is empty. It does not use the message of the tag.

If a check fails:

1. Delete the tag: `git push origin :refs/tags/v0.3.2 && git tag -d v0.3.2`.
2. Correct the problem.
3. Tag again.

A higher version tag that was never released blocks all lower versions until you delete it.

### The jobs

The signing secrets are never on a machine that compiles third-party code or installs tools.

| Job | Work | Secrets |
|---|---|---|
| **prepare** | Checks the tag, the notes and the setup | None |
| **build** | Builds a universal app with the version of the tag and the number of commits as the build number | None |
| **sign** | Waits for your approval. Signs the app with the Developer ID in a temporary keychain. Notarizes and staples the app and the disk image. Deletes the keychain. Signs the image and the update feed for Sparkle | `release` environment |
| **publish** | Checks the signature of the update against the key in the app. Publishes `Kiri-0.2.0.dmg`, its SHA-256 and `appcast.xml` as release `v0.2.0`. This is the only job that can write to the repository | The workflow's own `GITHUB_TOKEN` |
| **symbols** | Uploads the debug symbols to Vaka | `symbols` environment |

- The repository must be **public**. Sparkle downloads updates without a login, and the files of a private repository return a 404 error.
- The workflow stops before the long build in these cases: the update key is not in `App/project.yml`, the repository is not public, or the release exists already.
- A missing secret stops the workflow when **sign** starts, because this is the first job that can read the secrets.
- If the pair of update keys does not match, the release fails. Without this check, each update would fail on the user's Mac.

### One-time setup for GitHub

Run `scripts/release-setup.sh` on your Mac, in the repository. It does all the steps and asks before each one. It needs the GitHub CLI: `brew install gh && gh auth login`.

To do the steps by hand:

1. **Make the repository public:** Settings ▸ General ▸ Danger Zone ▸ Change visibility, or `gh repo edit ErikHellman/kiri --visibility public --accept-visibility-change-consequences`. The code and its full history become visible. Make sure that no secret was ever committed.
2. **Make the update signing key.** Sparkle checks each update with an EdDSA key. Use [the tools of Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1) (`bin/` in `Sparkle-2.10.1.tar.xz`):
   ```sh
   ./bin/generate_keys            # makes the key and keeps it in your login keychain
   ./bin/generate_keys -p         # prints the public key
   ./bin/generate_keys -x sparkle-private-key   # exports the private key, for the secret
   ```
   - Put the public key in `App/project.yml` as `KIRI_SPARKLE_PUBLIC_KEY` and commit it.
   - Put the private key in the `SPARKLE_PRIVATE_KEY` secret. Then delete the exported file.
   - **Do not lose the key in the keychain.** The installed copies of Kiri accept only updates that this key signed.
3. **Export the Developer ID as a .p12 file:** Keychain Access ▸ login ▸ My Certificates ▸ "Developer ID Application: Hellman Software AB (72AFW5CP97)" ▸ right-click ▸ Export… ▸ .p12, with a password.
4. **Make an App Store Connect API key** for the notarization: [App Store Connect ▸ Users and Access ▸ Integrations ▸ App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api) ▸ Team Keys ▸ +, access **Developer**. Download `AuthKey_XXXXXXXXXX.p8`. You can download it only one time. Note the key ID and the issuer ID above the list.
5. **Add the secrets** to the [`release` environment](https://github.com/ErikHellman/kiri/settings/environments) (Settings ▸ Environments ▸ release ▸ Environment secrets). Add `VAKA_TOKEN` to the `symbols` environment. Do **not** use repository secrets, because a workflow on any branch can read those. The script makes both environments if they do not exist, and offers to delete old secrets at the repository level.

| Secret | Content | Source |
| --- | --- | --- |
| `DEVELOPER_ID_P12` | The .p12 file as base64 | `base64 -i DeveloperID.p12 \| pbcopy` |
| `DEVELOPER_ID_P12_PASSWORD` | Its export password | Step 3 |
| `NOTARY_KEY_P8` | The full text of the .p8 file, with the `-----BEGIN PRIVATE KEY-----` line | `pbcopy < AuthKey_XXXXXXXXXX.p8` |
| `NOTARY_KEY_ID` | The ID of the API key, such as `XXXXXXXXXX` | Step 4 |
| `NOTARY_ISSUER_ID` | The issuer ID, a UUID | Step 4 |
| `SPARKLE_PRIVATE_KEY` | The exported EdDSA private key | `pbcopy < sparkle-private-key` |
| `VAKA_TOKEN` (optional, in `symbols`) | A Vaka API token with write access to the project `kiri-macos`, to upload the dSYMs | The Vaka admin UI, https://vaka.hellman.cloud/ui |

`KIRI_FEED_URL` in `App/project.yml` must point to the releases of this repository. If it does not, for example in a fork, the workflow does not run.

When you renew the Developer ID certificate, export and store the new .p12 file.

### Protection

A release installs itself on each Mac that runs Kiri. These GitHub settings protect the release process. They are settings of the repository, not files in it. To see them, use `gh api repos/ErikHellman/kiri/rulesets`, `…/environments/release` and `…/immutable-releases`.

- **Version tags** (`v*`) have a ruleset. Only the administrator of the repository can create, move or delete one. You can still delete the tag of a run that stopped early.
- **The `release` environment** contains the signing secrets. Only `v*` tags can use it, so a workflow on a branch cannot read them. It waits for your approval, so a tag alone does not release. "Allow administrators to bypass configured protection rules" is off.
- **The `symbols` environment** contains the Vaka token, separate from the machine that signs. Only `v*` tags can use it. It needs no approval.
- **Releases are immutable.** After publication, no one can change or remove the files or the tag of a release. The workflow uploads all files to a draft and publishes as the last step, because immutable releases need this. You cannot repair a bad release. Release the next version.
- **Actions** can use only actions from GitHub, pinned to a commit. A pull request from a fork runs nothing until you approve it.

`release.yml` checks the tag itself: a correct version, on a commit of `main`.

## Release notes

Each release has one file, `docs/release-notes/<version>.md`, without a `v`. For example: `docs/release-notes/0.3.2.md`. The same text shows in three places: the GitHub release, the update window of Sparkle, and the What's new notice in the app. The app bundles this folder, so do not put other files in it.

**Include all changes since the previous release.** To list them:

```sh
git fetch origin main --tags
PREV=$(git describe --tags --abbrev=0 origin/main)
git log --no-merges --format='%h %s' "$PREV"..origin/main
gh pr list --state merged --base main --search "merged:>=$(git log -1 --format=%cs "$PREV")" --json number,title
```

- Write a bullet for each change that a user can notice, not only for the large features.
- Leave out changes that affect only the repository, CI, the website or the docs.
- If users can see no change in the release, say so in one bullet, as 0.3.1 does.

**How to write them:**

- Use one `- ` bullet for each change, in plain words for users. Do not use commit subjects or names from the code. Say what the user can do now, or what works better.
- **Use one or two sentences for each bullet.** The What's new notice shows them on the empty editor page, which has little space.
- A new feature can start with its name in bold and its location: `- **Send Feedback** (Help ▸ Send Feedback…): tell us what's not working.`
- Put new features first, then improvements, then fixes.
- Do not add a heading. The version is the title in all three places.
- Use only the Markdown that `scripts/appcast.py` supports: paragraphs, `- ` lists, `` `code` ``, `**bold**` and `[links](https://…)`. Tables, images, nested lists and `_italics_` do not show correctly in the update window.

Check the file before you merge it:

```sh
scripts/release-notes.sh 0.3.2
```

## The App Store edition

The release workflow does not build the App Store edition yet. To build it on your Mac:

```sh
scripts/build.sh --app-store
```

- The result is `build/AppStore/Kiri.app`. Its signature is ad hoc, with the entitlements of `App/AppStore/KiriAppStore.entitlements`. You cannot upload it: an upload needs a certificate and a profile from Apple.
- The script ends with `scripts/check-appstore.py`. This check fails if the app contains Sparkle, an `SU…` key or a private call, or if the signature does not have exactly these entitlements. To check another build, run `scripts/check-appstore.py <Kiri.app>`.
- The nightly build makes and checks the same edition. Pull requests do not, because the build takes as long as the build of Kiri.
- The app has the bundle identifier of the installed Kiri. If you start it, macOS makes a sandbox container for `se.hellsoft.kiri`, and it can open files in place of the installed Kiri.

## Updates

The edition on GitHub updates itself with [Sparkle](https://sparkle-project.org) 2 (`App/Kiri/Updater.swift`).

- **Check for Updates…** in the Kiri menu checks immediately, and says if Kiri is up to date.
- **The daily check** runs in the background. Kiri downloads a new version, checks it against `SUPublicEDKey`, and installs it when Kiri quits. Settings ▸ General ▸ Updates turns the daily check off and shows the current version.
- **The feed** is `https://github.com/ErikHellman/kiri/releases/latest/download/appcast.xml` (`KIRI_FEED_URL`). It is always the `appcast.xml` of the newest release, and contains only that version (`scripts/appcast.py`).
- **The build number** (`CFBundleVersion`) decides if a version is newer. It is the number of commits. Thus you must tag a commit after the commit of the last release. A second tag on the same commit gets the same build number, and installed copies do not see it as an update.
- **The feed has a signature**, which includes the release notes. Kiri requires it (`SURequireSignedFeed`), and checks the signature of the disk image before it opens the image (`SUVerifyUpdateBeforeExtraction`). The release workflow signs `appcast.xml` with `sign_update` as the last step. If one character of the feed changes after that, Kiri refuses it until you sign it again.
- **Builds without a public key or a feed** do not update themselves. Check for Updates… is off, and Settings says so. Self-tests never start Sparkle.

The App Store updates the other edition.

`scripts/codesign-app.sh` signs the helpers of Sparkle in `Kiri.app` (the installer and the `Autoupdate` tool) one at a time, from the inside to the outside. `scripts/build.sh` and `scripts/dmg.sh` both use it. Do not use `codesign --deep`: it has no fixed order, and the documentation of Sparkle warns against it.

**To offer a release from your Mac as an update** (the workflow is simpler):

1. Sign the disk image: `./bin/sign_update build/Kiri-<version>.dmg`.
2. Write the feed: `scripts/appcast.py --notes docs/release-notes/<version>.md`, with the other options in the script's header.
3. Sign the feed last, because this writes the signature into the file: `./bin/sign_update build/appcast.xml`.
4. Attach both files to a release in this repository, with the same notes.

## Crash reports

Kiri sends crashes and hangs to [Vaka](https://vaka.hellman.cloud), project `kiri-macos` (`App/Kiri/Telemetry.swift`). The privacy page of the website, `site/privacy.html`, lists what Kiri collects.

Release builds have no symbols, so a report contains only addresses. The release workflow uploads the dSYMs for the version of the tag. Vaka then shows function names, files and lines. Without the `VAKA_TOKEN` secret, the workflow only shows a warning.

For a release from your Mac, upload the dSYMs yourself:

```sh
for f in build/DerivedData/Build/Products/Release/*.dSYM/Contents/Resources/DWARF/*; do
  curl -H "Authorization: Bearer $VAKA_TOKEN" --form-string kind=native --form-string release=<version> \
    -F "file=@$f" https://vaka.hellman.cloud/api/v1/projects/kiri-macos/artifacts
done
```
