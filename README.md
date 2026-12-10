# Discothēcē for Mac

Companion to the [Discothēcē Android app](https://github.com/petroskon18/discothece). Pick a record from your Discogs collection, record it side by side from a turntable, and get one album file per record with a chapter per song, tags and cover art: a lossless ALAC master and an iPod Classic copy (`.m4b`).

Work in progress. See `docs/build-instructions.md` for the specification and `docs/design-notes.md` for the design.

## What you need

- macOS 14 or later.
- A turntable with a **phono preamp** (built in or separate) and a way into the Mac: a USB phono preamp or a USB audio interface. Most Macs have no line-in.
- A Discogs account and a personal access token (discogs.com → Settings → Developers → Generate new token).
- FFmpeg. During development: `brew install ffmpeg`.

## Build

Xcode isn't required: the app is a Swift package built with the Command Line Tools.

```bash
scripts/test.sh             # unit tests (Swift Testing)
scripts/run.sh              # build build/Discothēcē.app and open it
scripts/bundle.sh release   # universal release build
```

Worth doing once: `scripts/make-dev-cert.sh` makes a local self-signed "Discothece Development" certificate that `bundle.sh` then signs with. Without it every build is signed ad hoc, and macOS asks for audio input access again after each rebuild.

Notes on building without Xcode (all handled by `scripts/env.sh`):

- Tests use **Swift Testing**, not XCTest (XCTest ships only with Xcode).
- Builds use the newest **macOS 26 SDK**: the macOS 27 SDK makes SwiftUI's `@State` a macro whose plugin ships only with Xcode. The app still targets macOS 14.
- Colours are defined in code and the icon is a hand-built `.icns` (`scripts/make-icon.swift`) instead of an asset catalog; strings are localisation-ready via `String(localized:)`.
- During development the Keychain still asks once per rebuild before handing the Discogs token to the app (a self-signed app is identified by its exact build). Developer ID builds don't have this.

## Discogs sign-in

"Sign in with Discogs" needs a Discogs app registration. On discogs.com open **Settings → Developers → Create an Application**, set the callback URL to `discothece://oauth`, then copy `Config/discogs-app.env.example` to `Config/discogs-app.env` and fill in the consumer key and secret. That file is git-ignored; `scripts/bundle.sh` puts the values into the app's Info.plist. Without it the app builds fine and offers personal-token sign-in only.

## Licence

MIT. Data provided by Discogs.
