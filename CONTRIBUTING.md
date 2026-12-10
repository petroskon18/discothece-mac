# Contributing

Thanks for helping. Discothēcē for Mac is a small personal project, so please open an issue
before a large change.

## Getting started

- macOS 14 or later with the Command Line Tools (`xcode-select --install`); Xcode isn't needed.
- `brew install ffmpeg` for development (or `scripts/build-ffmpeg.sh` for the bundled build).
- `scripts/test.sh` runs the tests; `scripts/run.sh` builds and opens the app.

## Ground rules

- **No secrets or personal data** in commits: no tokens, keys, usernames, field ids or paths.
  The Discogs app key lives only in the git-ignored `Config/discogs-app.env`. Tests use fixtures,
  never live credentials.
- **Discogs is the owner's catalogue.** The app's only write is the `Digitized` collection field.
  Don't add writes that move, remove or reorganise anything.
- **Audio stays raw.** The master is untouched; the iPod copy gets one static gain, nothing else.
- Keep processing off the main actor, use `String(localized:)` for every user-facing string, and
  give every control a VoiceOver label.
- New behaviour gets a test in `Tests/DiscotheceCoreTests` (Swift Testing). Audio tests generate
  their own synthetic audio.

## Pull requests

Describe what changed and how you checked it (tests, and what you tried in the app). CI builds the
app and runs the tests on every push.
