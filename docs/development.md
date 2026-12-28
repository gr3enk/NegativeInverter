# Development

## Structure

- `NegativeInverter.lrplugin/`: the plug-in. `Inverter.lua` contains dialog, workflow and catalog access.
- `helper/neginvert.c`: analysis and inversion of the sensor data. The model is explained at the top of the file.
- `scripts/`: build, packaging, versioning, linting
- `tests/`: unit tests with synthetic scans and a fake Lightroom SDK

For each photo, the Adobe DNG Converter unpacks the raw file, `neginvert` inverts it, and the converter compresses
the result again.

## Setup

You need macOS with the Xcode Command Line Tools and Python 3.12. The Windows program is cross-compiled.

```sh
scripts/build.sh                      # helper program, required before using the plug-in from this folder
brew install mingw-w64                # optional, for the Windows program
scripts/build-windows.sh
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
```

Then add `NegativeInverter.lrplugin` from this folder in Lightroom's Plug-in Manager. After changes to the Lua code,
reload the plug-in there or restart Lightroom.

## Tests and linting

```sh
pytest
scripts/lint.sh
```

`lint.sh` skips the Lua check if `luacheck` is not installed (`luarocks install luacheck`). On GitHub it always runs.

On GitHub, the unit tests run on macOS and Windows. The Windows run uses the same `neginvert.exe` that a release
contains.

Lightroom and the DNG Converter are not available on GitHub, so the tests fake both. To also run them with the real
converter and real scans:

```sh
NEGINVERT_RAW_FILES="/path/a.NEF:/path/b.NEF" pytest
```

Test in Lightroom itself before a release, the dialog in particular, ideally on both systems.

## Versions

Versions follow `MAJOR.MINOR.PATCH`. The git tags (`v1.2.3`) are the only source of the version number.

- `scripts/package.sh` creates `dist/NegativeInverter-<version>.zip`. Outside of the release workflow, the version is
  always the latest release plus `-DEV`, for example `1.2.3-DEV`.
- The plug-in in this folder always reports `0.0.0-DEV`.

Lightroom shows the version in the Plug-in Manager.

## Releases

One-time preparation: [set up signing](#signing-and-notarization).

1. On GitHub, open **Actions › Release › Run workflow** on the default branch.
2. Choose `PATCH` (fixes), `MINOR` (new features) or `MAJOR` (breaking changes).

The workflow runs linting and tests, builds, signs and notarizes the plug-in, and publishes the tag and the release with the zip file.
Without an earlier release, counting starts at `0.0.0`, so `MAJOR` creates `1.0.0`.

## Signing and notarization

macOS blocks downloaded programs that are not notarized by Apple. The release workflow therefore signs the helper
program and submits it to Apple. This needs a paid Apple Developer account and five repository secrets
(**Settings › Secrets and variables › Actions**).

**Certificate.** It must be of the type *Developer ID Application*. *Apple Development* and *Apple Distribution* do
not work here. Only the account holder can create it.

1. Xcode › Settings › Accounts › select your team › Manage Certificates › **+** › **Developer ID Application**.
2. In Keychain Access under *My Certificates*, right-click the certificate and export it as a `.p12` file with a
   password. The private key must be included.

**API key.** In [App Store Connect](https://appstoreconnect.apple.com/access/integrations/api) under Users and
Access › Integrations › App Store Connect API › **Team Keys**, create a key with the role *Developer*. The `.p8` file
can only be downloaded once.

| Secret | Value |
| --- | --- |
| `APPLE_CERTIFICATE_P12` | the `.p12` file, base64 encoded |
| `APPLE_CERTIFICATE_PASSWORD` | the password of the `.p12` file |
| `APPLE_API_KEY` | content of the `.p8` file |
| `APPLE_API_KEY_ID` | key ID shown next to the key |
| `APPLE_API_ISSUER_ID` | issuer ID shown above the list of keys |

With the GitHub CLI, the values do not appear on screen or in the shell history:

```sh
base64 -i certificate.p12 | gh secret set APPLE_CERTIFICATE_P12
gh secret set APPLE_CERTIFICATE_PASSWORD
gh secret set APPLE_API_KEY < AuthKey_XXXXXXXXXX.p8
gh secret set APPLE_API_KEY_ID
gh secret set APPLE_API_ISSUER_ID
```

**Waiting times.** Apple usually answers within minutes, but the first submissions of an account can take hours or
days. The workflow gives up after 20 minutes without publishing anything. Check the submissions from your Mac, and run
the workflow again once Apple has accepted one:

```sh
xcrun notarytool history --key AuthKey_XXXXXXXXXX.p8 --key-id KEY_ID --issuer ISSUER_ID
```

Never commit these files.

Local `-DEV` builds are not signed and do not need to be, because macOS only checks downloaded files. The Windows
program is not signed either, that would need a separate certificate.
