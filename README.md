# Discothēcē for Mac

Companion to the [Discothēcē Android app](https://github.com/petroskon18/discothece). Pick a record from your Discogs collection, record it side by side from a turntable, and get one album file per record with a chapter per song, tags and cover art: a lossless ALAC master and an iPod Classic copy (`.m4b`, filed under Audiobooks).

See `docs/build-instructions.md` for the full specification and `docs/design-notes.md` for the design.

## Download

Get the latest `.dmg` from [Releases](https://github.com/petroskon18/discothece-mac/releases). It runs on macOS 14 or later, on Apple Silicon and Intel, and includes FFmpeg.

**Opening it the first time.** The app isn't notarized by Apple, so macOS stops it on first launch:

1. Drag Discothēcē to Applications and open it. When macOS says it can't check the app, press **Done**.
2. Open **System Settings → Privacy & Security**, scroll down and press **Open Anyway** next to Discothēcē. Confirm with your password or Touch ID.

You do this once per version. On macOS 14 you can instead right-click the app, choose **Open**, and press **Open**. Because the app isn't signed with an Apple Developer ID, macOS may also ask again for audio input access after an update.

## How it works

1. **Library.** Your Discogs collection as covers or a list, filtered by Not digitized / Digitized.
2. **Record.** Choose a record and press Start recording. Put on each side when asked and press **Record side** (or R). Recording stops by itself a few seconds into the run-out groove. Each side is its own take, so flipping the record is never recorded. The silence before the needle drop is trimmed; the drop itself is kept.
3. **Check the track marks.** The app suggests where each song starts, from the Discogs track lengths when there are any and from the quiet gaps between songs otherwise. You can then drag the marks, listen around them and fix the titles.
4. **Export.** You get one album folder in `~/Music/Discothēcē/` containing:
   - `Artist - Album (Year).m4a`, the lossless master (ALAC, untouched audio). You can turn this off.
   - `Artist - Album (Year).m4b`, the iPod copy (AAC 256 kbps, 44.1 kHz). It gets one gentle, fixed loudness gain towards −16 LUFS, with no compression.
   - `cover.jpg` and `session.json`, which a re-export needs.
   - optionally, a `.cue` sheet for Rockbox.
5. **Afterwards.**
   - The iPod copy can go straight into Apple Music. Sync your iPod in Finder and the album appears under Audiobooks.
   - Today's date is written to the record's **Digitized** field on Discogs. That is the app's only write to Discogs, and it never moves records between folders.

**History** lists every exported album. From there you can:
- edit the marks and export again;
- regenerate the iPod copy from the master;
- add the album to Apple Music;
- tidy up old raw recordings.

## Setting up

### 1. A turntable connection

Most Macs have no line-in: the headphone jack on Apple Silicon Macs is output only. You need:

- **A phono preamp.** Many turntables have one built in (a "LINE/PHONO" switch); otherwise it's a separate box. A turntable's raw output is far too quiet and unequalised for any line input.
- **A way into the Mac.** That's either a USB audio interface or a USB phono preamp that does both jobs.

In **Settings → Audio**, choose the device and the pair of channels the turntable is on. Set the interface's gain so the loudest passages peak around −6 dBFS on the meter. The app records 24-bit/96 kHz stereo and warns you if a side clips.

macOS asks once for permission to use audio input. It asks for any input device, not only microphones.

### 2. Discogs

Open **Set up** and choose **Sign in with Discogs**. You sign in on discogs.com, so the app never sees your password. A personal access token also works; you make one at discogs.com → Settings → Developers. Either way, the sign-in is kept in your Mac's Keychain.

The app then needs a custom collection field to record when each record was digitized:

1. On discogs.com, open [Manage Custom Fields](https://www.discogs.com/settings/collection-fields).
2. Press **Add Field**, name it **Digitized** and set the type to **Text Area**.
3. Press **Save Changes**, then press **Check again** in the app.

Discogs' API can't create fields, which is why this step is manual. If you'd rather use another name, set it in **Settings → Export → Discogs**. Export works before the field exists: the date waits in a queue and is retried automatically.

### 3. FFmpeg

The app uses FFmpeg to join, encode and tag the audio. Building from source? Install it with [Homebrew](https://brew.sh):

```bash
brew install ffmpeg
```

The downloaded app has its own copy of FFmpeg, so you can skip this step. Builds from source look for FFmpeg in `/opt/homebrew/bin` or `/usr/local/bin`, and **Set up** shows what it found. The iPod copy uses Apple's AAC encoder (`aac_at`), which Homebrew's FFmpeg includes. A build without it falls back to FFmpeg's own AAC encoder, with the setting the iPod Classic needs.

### 4. Settings worth knowing

- **Make a lossless master (ALAC):** on by default. Turn it off to make only the iPod copy.
- **Add the iPod copy to Apple Music:** the app adds it through Music, which asks once for permission. If you say no, it uses Music's "Automatically Add to Music" folder instead.
- **Keep run-out groove (2 s):** ends each side about one turn into the run-out groove instead of on the fade. You can change it per album in the editor.
- **Write a .cue sheet for Rockbox:** off by default, and not yet tested on Rockbox.
- **Keep raw recordings:** the side recordings are kept after export so you can move marks and export again. An LP side at 24/96 takes about 0.5–0.9 GB.
  - After 30 days (adjustable), History offers to move them to the Trash. Nothing is deleted without asking.
  - Once they're gone, you can still regenerate the iPod copy from the master.

## Keyboard

| Where | Key | Action |
|---|---|---|
| Library | ⌘1 / ⌘2 | Covers / list |
| Library | ⌘R | Sync with Discogs |
| Recording | R or Return | Record side |
| Editor | ← / → | Move the selected mark by 0.1 s (⇧ for 1 s) |
| Editor | Space | Play 3 s either side of the selected mark |
| Editor | M | Add a mark at the playhead |
| Editor | Delete | Remove the selected mark |
| Editor | ⌘+ / ⌘− / ⌘0 | Zoom in / out / fit |
| Editor | ⌘E | Export |

Every control has a VoiceOver label. With VoiceOver you can move the editor's marks using its increment and decrement actions. The app follows light and dark mode and Reduce Motion.

## Building

Xcode isn't required: the app is a Swift package built with the Command Line Tools.

```bash
scripts/test.sh             # unit tests (Swift Testing)
scripts/run.sh              # build build/Discothēcē.app and open it
scripts/build-ffmpeg.sh     # LGPL universal FFmpeg for bundling (downloads the FFmpeg source)
scripts/bundle.sh release   # universal release build with FFmpeg inside
scripts/make-dmg.sh         # release build packed into build/Discothece-<version>.dmg
```

It's worth running `scripts/make-dev-cert.sh` once. It makes a local self-signed "Discothece Development" certificate that `bundle.sh` then signs with. Without it, every build is signed ad hoc and macOS asks for audio input access again after each rebuild.

Notes on building without Xcode (all handled by `scripts/env.sh`):

- Tests use **Swift Testing**, not XCTest, because XCTest ships only with Xcode.
- Builds use the newest **macOS 26 SDK**, because the macOS 27 SDK makes SwiftUI's `@State` a macro whose plugin ships only with Xcode. The app still targets macOS 14.
- Colours are defined in code, and the icon is a hand-built `.icns` (`scripts/make-icon.swift`) instead of an asset catalog. Strings are ready for localisation through `String(localized:)`.
- During development, the Keychain asks once per rebuild before handing the Discogs sign-in to the app, because a self-signed app is identified by its exact build. Developer ID builds don't have this.

### Discogs app registration (for "Sign in with Discogs")

"Sign in with Discogs" needs a Discogs app registration:

1. On discogs.com, open **Settings → Developers → Create an Application** and set the callback URL to `discothece://oauth`.
2. Copy `Config/discogs-app.env.example` to `Config/discogs-app.env` and fill in the consumer key and secret. That file is git-ignored.
3. `scripts/bundle.sh` puts the values into the app's Info.plist.
4. Release builds (`scripts/bundle.sh release`, `scripts/make-dmg.sh`) read `Config/discogs-app-release.env` instead. Register a separate app for builds you publish: anyone can read the key out of a published app, and a separate one can be revoked without touching your own.

Without that file, the app still builds and offers personal-token sign-in only.

## Licence

MIT. The bundled FFmpeg is LGPL and the fonts are OFL: see `THIRD_PARTY_NOTICES.md`. Data provided by Discogs. Not affiliated with Discogs or Apple. Contributions welcome: see `CONTRIBUTING.md`.
