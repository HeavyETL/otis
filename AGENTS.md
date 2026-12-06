# otis

A macOS menu-bar dictation app. Hold the microphone key (F5 on supported
Apple keyboards), speak, release; the transcript is typed at the cursor.
Transcription runs on-device through MLX (`mlx-audio-swift`). Otis includes
terminal-oriented voice commands, setup guidance, and a recording pill.

Requires macOS 14+ on Apple Silicon. Model downloads require internet access.

Production packages are published to
[GitHub releases](https://github.com/HeavyETL/otis-releases/releases).
For a local staging build, see [Build and run](#build-and-run).

## Setup and use

Launch the app and follow **Setup…** to grant Microphone and Accessibility
access, configure the recording key, and choose a model. Setup reopens on
first launch or when required permissions need attention. Staging permission
prompts use the name **Otis Staging**.

- **Hold to dictate:** hold the recording key while speaking, then release
  to transcribe and insert the result at the cursor.
- **Tap to toggle:** a short tap starts hands-free recording. Pauses split
  speech into transcribed segments; tap again to finish recording. By
  default, 30 seconds without speech also finishes it; change the time
  (minimum 30 seconds) or turn this off in **Settings → General**.
- **Switch mode:** hold the recording key and press the mode-switch key
  (default `5`) to cycle Verbatim, Dictation, and Command. Verbatim is
  skipped while Underdog Bark 3.0 Clean is the active model.

The default recording key is the microphone key. Choose Fn (Globe), a
custom key, or a middle/side mouse button in **Settings → Shortcuts**. A
mouse button used for recording no longer performs its normal click.
Recording and mode switching must use different keys.

**Settings → General** controls the dictation mode, microphone, and launch
at login. Modes are:

| Mode | Text handling |
|---|---|
| Verbatim | Inserts the transcript without voice-command interpretation. |
| Dictation | Preserves dictated text and recognizes send/stop commands. |
| Command (default) | Also replaces symbol words, lowercases the initial letter, and removes a final period. |

Bark Clean removes filler words, so Verbatim is hidden in the menu, settings
and mode cycle while it is active. Activating it in Verbatim switches the
mode to Dictation; nothing switches back automatically.

A trailing “send” presses Return after successful insertion in Dictation or
Command mode. A standalone “stop”, “escape”, or “cancel” presses Escape in
these modes, but is ignored while toggle recording is active. See
[voice commands](docs/voice-commands.md) for terminators and symbol phrases.

**Setup…** remains available for diagnostics and permission recovery. Its
“Permissions needed” label and red count badge appear while Microphone or
Accessibility access is missing. Blocked or failed insertion beeps and posts
a macOS notification. Secure Input guidance asks you to leave the password
field or disable Secure Keyboard Entry; other failures warn that insertion
may be partial, so check the target before retrying. Pressing the
recording key while the selected microphone is disconnected records
nothing and posts a "<microphone> disconnected" notification; its
**Switch to System Default** button changes the microphone setting and
closes the notification. While the MacBook lid is closed, macOS turns off
the built-in microphone; pressing the key with it selected records nothing
and posts a "<microphone> is off" notification. A microphone that sends
only digital silence ends the recording with a "No audio from
<microphone>" notification. macOS asks for notification permission the
first time one is posted.

## Models

**Settings → Models** lists the current model, downloaded models, and models
available to download, with progress, failure/retry status, and model details.
The current catalog includes:

| Model | Language coverage in Otis |
|---|---|
| Whisper Base (English) | English |
| Whisper Small (English) | English |
| Whisper Large v3 Turbo | Multilingual |
| Parakeet TDT 0.6B v3 (BF16) | Multilingual |
| Cohere Transcribe (8-bit) | English |
| Cohere Transcribe (4-bit) | English |
| Underdog Bark 3.0 Clean (4-bit) | English (drops fillers; no Verbatim mode) |

Whisper Base is the launch fallback when no saved selection exists. Setup
suggests Whisper Base below 16 GiB of physical memory, Parakeet from 16 to
less than 32 GiB, and Cohere 8-bit at 32 GiB or more. These are suggestions,
not minimum memory requirements. Cohere currently uses its English runtime
default.

## Build and run

Development requires Xcode with a Swift 6.1-compatible toolchain, `jq`, and
a code-signing identity. The package uses Swift 5 language mode. Staging
signing defaults to the local `otis_local_sign_test` certificate; override
it with `OTIS_SIGN_IDENTITY`.

```sh
scripts/build.sh                  # test, build, sign, and install staging
scripts/build.sh --skip-tests     # build without running swift test
open ~/Applications/Otis\ Staging.app
scripts/watch.sh                  # run newest staging/debug binary and watch
```

`build.sh` does not launch the app. `watch.sh` restarts when an existing
staging or debug binary is replaced; it does not watch source or build it.
Its terminal output includes recognized text, processed text when changed,
and `startup:` timing milestones.

Otis has separate staging and production app identities:

| Channel | Command | Identity and signing | Result |
|---|---|---|---|
| Staging | `scripts/build.sh` | `Otis Staging.app`, `dev.szup.otis.staging`, local code signing | installed at `~/Applications/Otis Staging.app` |
| Production | `scripts/release.sh` | `Otis.app`, `dev.szup.otis`, Developer ID signing with hardened runtime | notarized, stapled, verified DMG under `.build/prod` |

Staging intermediates live under `.build/staging-xcode` and `.build/staging`.
Production builds under `.build/prod-xcode`, signs and notarizes an isolated
candidate, then publishes the verified DMG and checksum under `.build/prod`.
It does not install `~/Applications/Otis.app`. Staging and production can
coexist with separate permissions, preferences, and launch-at-login settings.

### Logs

Otis logs through `os.Logger`. The subsystem is the bundle identifier
(`dev.szup.otis.staging` or `dev.szup.otis`), and categories are `startup`,
`dictation`, `mic`, `model`, `input` and `ui`.

```sh
scripts/logs.sh                   # stream staging, including debug lines
scripts/logs.sh --last 10m        # show stored staging entries
scripts/logs.sh --prod            # production subsystem
```

Staging logs show dictated text; production marks it private. Debug lines
are not stored, so they appear only while streaming. Messages are echoed to
stderr only when stderr is a terminal, so `watch.sh` output is unchanged.

## Updates and publishing

Production bundles use [Sparkle](https://sparkle-project.org/documentation/)
for **Check for Updates…** and permission-based automatic update checks.
DMG and Homebrew installs use the same updater. Staging and unbundled command
line runs do not start Sparkle.

`release.json` holds the next version/build and public Sparkle configuration.
Production packaging requires the Developer ID identity named in
`scripts/release.sh`, the `otis-notary` notarytool Keychain profile, and the
matching Sparkle signing key in the Keychain account `dev.szup.otis`. The
Sparkle key is separate from the Apple Developer ID certificate: back it up
securely, never commit it, and do not replace a distributed app's key without
planning key rotation. `scripts/sparkle.sh tools` downloads the pinned,
checksum-verified Sparkle tools if needed and prints their directory.

Publishing also requires `gh`, `jq`, and a GitHub App client ID/private-key
path (`HEAVYETL_CLIENT_ID` and `HEAVYETL_KEY_PATH`, supplied through the
environment or the ignored `.env`). Have the `otis-releases` checkout nested
here before running the release script so it receives the verified artifacts.

Before publishing, set a new, unused `MAJOR.MINOR.PATCH` version in
`release.json`. Keep build numbers increasing; `release.sh` advances the next
build after creating a verified artifact. It builds but does not run tests.

```sh
scripts/release.sh
scripts/publish.sh
# Optional release notes:
# scripts/publish.sh --notes-file path/to/notes
```

The first command signs, notarizes, staples, and verifies both the app and
DMG. The second verifies the checksum, signs the final DMG with Sparkle,
generates `appcast.xml`, and uploads four assets to a draft GitHub release:
the versioned DMG, checksum, appcast, and `Otis-macos-arm64-latest.dmg`. It
then publishes the release and refuses to replace an existing release tag.
The release repository's published-release workflow updates the
`HeavyETL/homebrew-tap` cask, including `auto_updates true`.

The configured stable feed is
`https://github.com/HeavyETL/otis-releases/releases/latest/download/appcast.xml`.
Existing apps without Sparkle need one manual or Homebrew upgrade first.
Homebrew users can explicitly include self-updating casks with
`brew upgrade --cask --greedy otis`.

To change the available-update prompt, edit `SettingsCopy.Updates` in
`Sources/otis/Preferences/SettingsCopy.swift` and rebuild. Bundling runs
`scripts/sparkle-copy.swift` to update the copied Sparkle framework's English
Base localization before signing; other translations remain unchanged.

## Further reading

- [Architecture](docs/architecture.md)
- [Voice commands](docs/voice-commands.md)
- [Bluetooth microphone](docs/bluetooth-mic-stutter.md)
- [Pinned microphone incident](docs/pinned-microphone-incident.md)

## Version control

This repo uses [Jujutsu (jj)](https://jj-vcs.github.io/jj/latest/),
colocated with git. Work with `jj` commands (`jj st`, `jj log`,
`jj describe -m "..."`, `jj new`).
