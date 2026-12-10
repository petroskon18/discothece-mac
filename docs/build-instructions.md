# Discothēcē for Mac — Build Instructions for Claude Code

> Companion macOS app to the Discothēcē Android app (repo: `petroskon18/discothece`).
> Spelling of the name everywhere in UI, bundle display name and folders: **Discothēcē** (with macrons).
> Bundle identifier / code identifiers may use plain ASCII: `Discothece`.

Read this whole document before writing code. Build in the milestone order at the end. Where this document says "owner's decision", do not change it without asking. Where it says "builder's call", use your judgement.

---

## 1. Purpose

The owner keeps a vinyl collection catalogued on Discogs. This app digitizes records for **personal backup and listening on a stock iPod Classic**:

1. Pick a record from the owner's Discogs collection.
2. Record it side by side from an audio input (turntable → phono preamp → Mac line-in or USB interface).
3. Produce **one file per album** with **a chapter per song**, full metadata and cover art.
4. Write back to Discogs that the record has been digitized.

Success = the owner puts a record on, presses Record, flips when told, confirms split points on a waveform, and gets an album that shows up on the iPod with a working chapter list, correct tags and artwork.

### Non-goals
- No audio restoration (no de-click, de-noise, EQ, rumble filter). Sound stays raw.
- No splitting into separate track files.
- No Windows/Linux, no web UI, no Electron.
- No marketplace, wantlist or collection-editing features beyond the "Digitized" field.

### Anti-goals (failure even if it "works")
- Cutting off the needle-drop pop at the start of any side.
- Recording the flip / disc change (arm lift, handling noise) into the output.
- Any lossy step touching the lossless master.
- Audible artefacts on the iPod (see AAC PNS note in §6).
- Overwriting or moving the owner's Discogs folder organisation.

---

## 2. Owner's decisions (fixed)

| Topic | Decision |
|---|---|
| Platform | Native macOS app, **Swift + SwiftUI**. |
| Track boundaries | **Automatic suggestion, then the owner confirms/adjusts on a waveform editor** before export. |
| Recording flow | **Each side is recorded as a separate take.** Flip/disc-change audio is never recorded. |
| Needle drop | **Keep the needle-drop pop at the start of every side** (trim dead air before it, keep ~0.5 s of pre-roll). |
| Outputs | **Both:** (a) lossless master, (b) iPod copy. The owner can turn the master off in Settings → Export ("Make a lossless master", on by default; added 2026-12-10 at the owner's request). |
| Master | ALAC in `.m4a`, same chapters, tags and cover. Untouched audio (no normalisation). |
| iPod copy | `.m4b` (audiobook) AAC-LC 256 kbps, 44.1 kHz/16-bit source, chapters, tags, cover. |
| Target device | **Stock iPod Classic**, synced via Finder/Apple Music. Rockbox may come later. |
| Processing | Raw audio. Only **gentle loudness normalisation on the iPod copy** (static gain, no compression/limiting). |
| Discogs write-back | Yes, via a **custom notes field named `Digitized`**, value = ISO date (e.g. `2026-12-09`). Do **not** move releases between folders. |

---

## 3. Builder's calls already made (change only with good reason, and say so)

- Minimum macOS: **14 (Sonoma)**. Apple Silicon + Intel universal build.
- Capture format: **24-bit / 96 kHz** WAV (or CAF) per side take, mono-sum never — always stereo.
- Distribution: **open source, published at the end** (see §12). Hardened runtime on; microphone entitlement + `NSMicrophoneUsageDescription` (needed for any audio input on macOS). **Owner's decision: GitHub Releases only (no Mac App Store)** → the app is **not sandboxed**; Developer ID signed and notarized.
- Encoding/muxing via **FFmpeg** (bundled binary inside the app, or detected Homebrew install at `/opt/homebrew/bin/ffmpeg` / `/usr/local/bin/ffmpeg`; show a clear setup screen if missing). FFmpeg must include the `aac_at` (AudioToolbox) encoder — Homebrew builds do.
- Chapter titles: `A1 · Song Title` (Discogs position + title).
- Album output folder: `~/Music/Discothēcē/<Album Artist>/<Album Title> (<Year>)/`, configurable in Settings.
- End of side: by default, trim the run-out groove loop and keep the natural fade of the last song plus ~2 s. **Owner's decision:** a setting **"Keep run-out groove (2 s)"** (off by default) instead keeps the first 2 s of the run-out click loop after the last song's fade (see §6.5).
- Cover art: master gets the full-resolution Discogs primary image (JPEG); iPod copy gets a 600×600 JPEG (faster sync, iPod displays fine).
- Loudness normalisation target for iPod copy: measure integrated loudness (EBU R128) of the whole album; apply a single static gain toward **−16 LUFS**, capped so true peak stays ≤ **−1 dBTP**. If the cap limits the gain, accept a quieter result. No limiter, no compressor.
- Optional extra (later milestone): export a `.cue` sidecar for Rockbox. Off by default.

---

## 4. Hardware constraint — tell the owner in the onboarding screen

Most current Macs (Apple Silicon MacBooks, Mac mini, Mac Studio) have a **3.5 mm headphone jack that is output-only**. Some older Macs had a line-in. The app must therefore:

- Work with **any Core Audio input device**: built-in line-in if present, or a USB audio interface / USB phono preamp.
- Let the owner pick the input device and channels in Settings; remember the choice; handle hot-plugging.
- Remind the owner in onboarding that a turntable needs a **phono preamp** (built-in or external) before line-level input.

---

## 5. Architecture

```
Discothece/
  App/                 DiscotheceApp.swift, AppState, Settings
  Discogs/             DiscogsClient (URLSession, async/await), models, rate limiter, cache
  Library/             LibraryView, ReleaseDetailView, filters, "Digitized" status
  Capture/             AudioCaptureEngine (AVAudioEngine/Core Audio), LevelMeter, TakeWriter
  Analysis/            NeedleDropDetector, RunoutDetector, BoundarySuggester, Waveform peaks
  Editor/              WaveformEditorView (per side), chapter markers, playback scrub
  Export/              FFmpegRunner, MetadataBuilder, ChapterWriter, Loudness, AppleMusicImporter
  Persistence/         SwiftData (or JSON) for sessions, takes, cache
  Resources/
Tests/
  Fixtures/            Discogs JSON fixtures, synthetic audio generators
```

Use Swift Concurrency throughout. Keep audio processing off the main actor. No third-party Swift packages are required; if you add one, justify it in the README.

---

## 6. Feature specification

### 6.1 Onboarding & settings
- Enter Discogs **username** and **personal access token** (owner generates it at discogs.com/settings/developers). Store the token in the **Keychain**, never in UserDefaults or files.
- Validate with `GET /oauth/identity`.
- Check FFmpeg presence and `aac_at` support (`ffmpeg -hide_banner -encoders | grep aac_at`).
- Pick audio input device + channel pair; show a live level meter.
- Check for the Discogs `Digitized` custom field (see 6.2). If missing, show step-by-step instructions to create it on the website (Collection → Settings/Customize → custom notes field, type text, name `Digitized`) and a "Check again" button. Discogs' API cannot create fields.
- **"Keep run-out groove (2 s)"** toggle (default off). Global default in Settings, overridable per album in the editor.
- Output folder, "Add iPod copy to Apple Music automatically" toggle, keep raw takes after export (default: keep for 30 days, then offer cleanup).

### 6.2 Discogs integration
Base URL `https://api.discogs.com`. Send `Authorization: Discogs token=<token>` and a descriptive `User-Agent` (e.g. `Discothece-Mac/1.0 +https://github.com/petroskon18/discothece`) on every request.

Endpoints:
- `GET /users/{username}/collection/folders/0/releases?per_page=100&page=N` — whole collection (folder 0 = All). Paginate via `pagination` object. Keep each item's `instance_id`, `folder_id`, `basic_information`, and `notes` (custom field values).
- `GET /releases/{release_id}` — full tracklist, images, artists, year, genres, styles, labels, formats (to know disc count).
- `GET /users/{username}/collection/fields` — find the field whose name is `Digitized` (case-insensitive); store its `id`.
- `POST /users/{username}/collection/folders/{folder_id}/releases/{release_id}/instances/{instance_id}/fields/{field_id}` with `value=<YYYY-MM-DD>` — write-back after a successful export. Expect `204`.

Rate limiting: authenticated limit is 60 requests/minute, moving 60 s window. Read `X-Discogs-Ratelimit-Remaining` on every response, throttle locally (token bucket), and back off on `429`. Fetching full release details for a large collection must be lazy (on open) or a background trickle, never a burst.

Caching: cache collection list, release JSON and cover images on disk (`~/Library/Caches/Discothece`). App opens instantly from cache; "Refresh" button re-syncs. Show last-synced time.

Tracklist parsing — be robust:
- Positions like `A1`, `A2`, `B1`, `C1`, `1-A1`, `A`, `AA`, `A1a`, or empty. Derive **side letter** from the leading letters; derive **disc** from side order (A/B = disc 1, C/D = disc 2…) unless an explicit disc prefix exists.
- Skip `type_ == "heading"` entries; for `type_ == "index"` use the index title and its `sub_tracks` positions.
- Durations (`"4:31"`) are often empty — treat as optional.
- Releases with no letter positions (e.g. `1`, `2`, …): ask the owner to assign sides in the editor (simple "side break after track N" control).

### 6.3 Library UI
- Grid/list of collection with cover thumbnails, artist, title, year, format.
- Search (artist/title/label), filters: **Not digitized / Digitized / All**, format (LP, 7", 12", box set).
- Digitized badge derived from the `Digitized` field value (and from local export history as a fallback).
- Release detail: cover, tracklist grouped by side, disc count, "Start recording" button. If already digitized, show existing files and "Re-record".

### 6.4 Recording session
Session model: `Release → [Disc] → [Side] → Take`. A session survives app quits (persist after each side) and can be resumed.

Flow per side:
1. Screen tells the owner exactly what to put on: "Disc 1 — Side A".
2. Level check: live stereo meter with peak hold and a **clipping warning** (any sample ≥ −0.5 dBFS). Recommend peaks around −6 dBFS.
3. Owner presses **Record side**. Recording starts immediately (owner may still be lowering the arm).
4. Live waveform + elapsed time. Buttons: **Stop side**, **Discard take**.
5. **Auto-stop on run-out groove** (see 6.5) with a 5 s countdown banner the owner can cancel. Manual Stop always works.
6. After stop: run needle-drop and run-out detection, show the trimmed result, then prompt for the next side ("Flip to Side B" / "Change to Disc 2 — Side C").
7. After the last side → go to the Editor.

Capture details: `AVAudioEngine` input tap (or AUHAL if device selection needs it) writing 24-bit/96 kHz PCM to disk in a streaming fashion (never hold a whole side in RAM). If the device can't do 96 kHz, use its native rate and note it. Prevent system sleep during recording (`ProcessInfo.beginActivity` with `.userInitiated` + `.idleSystemSleepDisabled`).

### 6.5 Analysis
**Needle-drop detection (start of each side)**
- Find the first large transient after a period of near-silence (input noise floor). Measure noise floor from the first ~0.5 s or the quietest 200 ms window.
- Trim everything before `needleDrop − 0.5 s`. Never trim after the transient.
- If no clear transient is found, don't trim; flag the side in the editor so the owner can set the start manually.

**Run-out groove detection (end of each side)**
- Run-out produces a periodic click at the rotation period: **1.8 s at 33⅓ rpm, 1.33 s at 45 rpm**, over low-level noise.
- Detect ≥ 4 regularly spaced transients at one of those periods with no music energy between them (use RMS in a mid band, e.g. 200 Hz–4 kHz, under a threshold relative to the side's music level).
- End of side, **toggle off** (default): cut where the run-out loop begins (the first run-out click), but never cut into the last song's fade (place the cut after RMS has fallen to the run-out level). Keep ~2 s of the fade/quiet groove before the first click, so no click is heard.
- End of side, **toggle on** ("Keep run-out groove (2 s)"): cut at **first run-out click + 2.0 s**, so the listener hears about one click at 33⅓ rpm (1–2 at 45 rpm). Apply a 50 ms fade-out at the cut so it doesn't end on a hard edge; never cut in the middle of a click transient (nudge the cut to the nearest quiet point within ±100 ms).
- The run-out start is stored as its own marker in the editor, so changing the toggle later only moves the side's end marker. Re-export never needs re-recording.
- Also used live for auto-stop.

**Track boundary suggestion (within a side)**
- Compute a short-term RMS envelope (e.g. 50 ms windows, mid-band filtered to ignore rumble and clicks; use median filtering so isolated crackle doesn't count).
- **If Discogs durations exist for the side**: compute expected boundaries from cumulative durations, scaled to the side's measured length; for each, search ±15 s for the lowest-energy gap and snap to its centre (or its start + 0.3 s).
- **Otherwise**: silence detection — gaps ≥ 1.0 s below an adaptive threshold (noise floor + ~6 dB), minimum track length 30 s; if the number of gaps found ≠ expected track count, keep the N−1 deepest/longest gaps.
- If tracks are seamless (no gap and no durations), place evenly and flag the side for manual adjustment.
- Every suggestion carries a confidence value; low-confidence markers are highlighted in the editor.

Reference prior art (MIT, Python): **VinylFlow** (`github.com/olimic1000/vinylflow`) uses silence detection (−40 dB, 1.5 s min silence, 30 s min track) with duration-based fallback and a WaveSurfer waveform editor. Use it as a behavioural reference only; reimplement in Swift (Accelerate/vDSP for filtering and RMS).

### 6.6 Waveform editor
- One lane per side, stacked in play order, with the Discogs tracklist alongside.
- Draggable markers: side start (needle-drop trim), track boundaries, side end. Marker labels show the chapter title.
- Click to play from a point; play ±3 s around a selected marker; keyboard nudging (←/→ 100 ms, ⇧ 1 s).
- Zoom (pinch / ⌘+ ⌘−), precomputed min/max peak overviews for fast drawing of 25-minute 96 kHz sides.
- Edit chapter titles inline (pre-filled from Discogs).
- **Export** is enabled only when every side has a start, an end, and the correct number of markers (or the owner overrides the count).

### 6.7 Assembly & export
1. For each side: cut `[start, end]` from the take (sample-accurate). Do **not** remove the needle-drop pop or crackle.
2. Concatenate sides in order with **no added gap** (each side naturally begins with its own needle drop).
3. Chapter list: one chapter per track, start time = side's offset in the album + marker time; first chapter of each side starts at that side's start (so the needle drop belongs to the side's first song).
4. Build intermediate PCM album file (24-bit, native rate).
5. **Master (ALAC .m4a)**: `ffmpeg -i album.wav -i chapters.ffmeta -map 0:a -map_metadata 1 -map_chapters 1 -c:a alac …` then tags + cover (step 7). Keep native bit depth/rate.
6. **iPod copy (.m4b)**:
   - Resample to 44.1 kHz with good SRC (`-af aresample=resampler=soxr:precision=28` if available, otherwise Apple's converter), dither to 16-bit.
   - Measure loudness (`ebur128` filter, or `loudnorm` in analysis mode) → compute static gain (target −16 LUFS, TP ≤ −1 dBTP) → apply with `volume=`.
   - Encode with **`aac_at`** (Apple AudioToolbox) at 256 kbps CBR/ABR. If only the native FFmpeg `aac` encoder is available, you **must** pass `-aac_pns 0` — iPod Classic decoders can't handle Perceptual Noise Substitution and play audible artefacts.
   - Mux as `.m4b` (`-f ipod` or `mp4` with `.m4b` extension), mark as audiobook: `-metadata media_type=2` (MP4 `stik` = Audiobook).
7. **Tags (both files)**: title = album title; artist & album artist = Discogs artists (joined properly, strip Discogs' ` (2)` disambiguation suffixes); album; year/date; genre = first Discogs genre (styles into comment or grouping); comment = `Discogs release <id> — https://www.discogs.com/release/<id>`; encoder = `Discothēcē`; cover as attached picture (`-disposition:v attached_pic`). Note: FFmpeg ignores **global** tags from an ffmetadata file when muxing MP4 (known bug) — pass tags via `-metadata` flags, use the ffmetadata file only for chapters.
8. **Chapters must work on the iPod.** iPods read **QuickTime-style chapter text tracks**; Nero `chpl` alone is not enough. After export, verify with `ffprobe -show_chapters` and inspect atoms. If FFmpeg's output doesn't carry a QuickTime chapter track, fall back to **mp4v2** (`mp4chaps --convert --chapter-qt` / `-Q`) or write the chapter track with `AVAssetWriter` + `AVTimedMetadataGroup`. The owner must test on the real iPod (Milestone 5 gate).
9. Write files atomically (temp file → rename) into the album folder: `<Artist> - <Album> (<Year>).m4a` and `… .m4b`, plus `cover.jpg` and `session.json` (Discogs id, side timings, markers, settings) so a re-export never needs re-recording.
10. **Apple Music**: if enabled, add the `.m4b` via AppleScript (`tell application "Music" to add POSIX file "…"`, needs Automation permission) or by copying into the "Automatically Add to Music" folder (locate it; don't hardcode). Show a note: "Sync your iPod in Finder; it will appear under Audiobooks."
11. **Discogs write-back**: POST the `Digitized` field value (today's date). On failure, queue and retry later; show status. Never block export on network.

Long albums: the iPod mis-seeks in audiobooks over ~13 h — irrelevant for normal LPs, but warn if a box set exceeds 12 h and offer per-disc files.

### 6.8 Re-export & history
- "Re-export" from `session.json` + kept raw takes (e.g. after tweaking markers or changing iPod bitrate).
- "Regenerate iPod copy from master" (ALAC → AAC) works even after raw takes are deleted, using chapters/tags from the master.

### 6.9 Optional (later): Rockbox `.cue`
Write `<album>.cue` next to the `.m4b` with `TRACK`/`INDEX 01` entries from chapters. Off by default. Mark as untested until the owner verifies on Rockbox.

---

## 6.10 Design & UI (owner's decision)

The Mac app must **look and feel like a sibling of the Android Discothēcē app**, while following **Apple's Human Interface Guidelines for macOS**. When the two conflict, the HIG wins on *behaviour and controls*, and the Android app wins on *identity* (colours, iconography style, naming, tone).

**Step 1: study the Android app first.** The Android project folder is available to you. Before designing any screen, read it and write `docs/design-notes.md` summarising:
- Colour palette (look in `res/values/colors.xml`, `themes.xml`, Compose `Color.kt` / `Theme.kt`), including dark-theme colours.
- Typography (fonts, weights, sizes), corner radii, spacing, elevation/shadows.
- App icon and logo assets (`res/mipmap-*`, `res/drawable`, any SVG/vector sources).
- Screen structure: how the library is shown (grid/list), cover-art treatment, detail screen layout, empty states, badges.
- Copy and tone: screen names, button labels, how "Discothēcē" is written.
Show the owner these notes plus a text sketch of the main Mac screens before building Milestone 2's UI.

**Step 2: translate to macOS, don't port.**
- Use native SwiftUI structure: `NavigationSplitView` (sidebar: Library, Recording, History, plus filters such as Not digitized / Digitized), a toolbar with search (`.searchable`), standard window/menu commands, and `Settings` scene (⌘,).
- Bring over the Android identity through an **accent colour** and asset-catalog colours (light + dark variants), cover-art-first layouts, the same names and labels, and the icon artwork redrawn to the **macOS app icon grid** (rounded-rect template, all sizes in the asset catalog).
- Don't copy Android-only patterns: no floating action buttons, no hamburger drawer, no Material ripples or snackbars. Use toolbar buttons, sidebar, sheets, alerts, and inline banners instead.
- SF Symbols for UI icons (e.g. `record.circle`, `stop.circle`, `waveform`, `opticaldisc`, `checkmark.seal`).
- Support **light and dark mode**, Dynamic Type where SwiftUI allows, full **keyboard navigation** and shortcuts (Space = play/pause in the editor, R = record side, ⌘E = export), **VoiceOver** labels on every control including waveform markers, and Reduce Motion.
- Window sizing: sensible minimum size; library grid adapts to width.
- If any Android brand colour fails WCAG AA contrast on macOS backgrounds, adjust its shade and note it in `design-notes.md`.

## 7. Error handling & edge cases
- Input device disappears mid-recording → stop cleanly, keep what was written, offer "Resume into a new take" or "Discard".
- Clipping during a take → mark the take; recommend re-recording the side at lower gain.
- Disk space check before recording (a 25 min stereo side at 24/96 ≈ 0.8 GB).
- Discogs offline → library works from cache; write-back queued.
- Release has fewer/more detected gaps than tracks → editor highlights the side; export still allowed after owner confirms.
- Unicode everywhere (Greek, macrons, accents) in filenames and tags; replace only `/` and `:` in filenames.

---

## 8. Testing
- **Unit tests** (XCTest): tracklist parsing (fixtures for single LP, 2LP, 7", index tracks, headings, missing durations, numeric positions); rate limiter; chapter time computation across sides; filename sanitising.
- **Analysis tests with synthetic audio** generated in tests: noise floor + click + tones with gaps → assert needle-drop trim keeps the click and ≤ 0.6 s before it; periodic 1.8 s clicks → run-out detected; with the run-out toggle off the output contains no run-out click, and with it on the output ends 2.0 s (±0.1 s) after the first click, with a fade; duration-guided boundary snapping within ±0.5 s.
- **Export tests**: run FFmpeg on a short synthetic album; assert with `ffprobe` that both files have the expected chapter count/times, tags, cover stream, ALAC/AAC codecs, `stik`=2 on `.m4b`, and no PNS (encoder = `aac_at` or `-aac_pns 0` used).
- **Manual gates** (ask the owner): real recording of one LP side; full 2-side album synced to the stock iPod Classic showing chapters, artwork, and audiobook placement.

---

## 9. Milestones (build and verify in order)
1. **Skeleton & settings** — SwiftUI app shell, Keychain token, identity check, FFmpeg detection, input device picker + level meter.
2. **Discogs library** — paginated collection sync with caching and throttling, search/filters, release detail with tracklist grouped by side/disc, `Digitized` field detection + onboarding instructions.
3. **Recording** — per-side takes to disk at 24/96, session persistence/resume, clipping warning, sleep prevention, needle-drop trim, run-out detection + auto-stop.
4. **Boundary suggestion + waveform editor** — envelope analysis, duration-guided and silence-based suggestions, editor with markers, playback, title editing.
5. **Export** — assembly, ALAC master, normalised AAC `.m4b`, tags, cover, chapters verified with ffprobe. **Gate:** owner confirms on the real iPod Classic (chapters visible under Audiobooks, artwork, correct order, needle drop at each side start, no flip noise).
6. **Write-back & Apple Music** — Discogs `Digitized` POST with retry queue, Apple Music import, re-export / regenerate from master.
7. **Polish** — history view, cleanup of old takes, README with setup (token, Discogs field, FFmpeg, audio interface), optional `.cue` export, accessibility pass (VoiceOver, keyboard), dark mode check.
8. **Publish** — see §12: licence and third-party notices, CI, notarized DMG, GitHub Release.

Before Milestone 2's UI: write `docs/design-notes.md` from the Android app and show the owner (§6.10).

At the end of each milestone: run tests, build, and summarise for the owner what to try.

---

## 10. Before you start
- Read the Android project folder you have access to (see §6.10) for branding and for any Discogs conventions it already uses (e.g. how it reads custom fields), and match them. Don't share code across platforms.
- Check the Android repo's licence and use the **same licence** for this repo, unless the owner says otherwise (§12).
- Confirm with the owner which audio input they'll use (built-in line-in vs USB interface) before tuning capture defaults.

## 12. Open source & publishing (owner's decision: open source, published at the end)

Build it as a public project from day one:
- **No secrets in the repo.** Every user enters their own Discogs username and personal access token at onboarding (Keychain). Nothing about the owner (username, paths, field IDs) is hard-coded. Tests use fixtures, never live credentials.
- **Multi-user ready.** Anything owner-specific (output folder, `Digitized` field name, normalisation target, run-out toggle) is a setting with the defaults in this document.
- **Licence:** same as the Android repo; add `LICENSE`, plus `THIRD_PARTY_NOTICES.md` for everything bundled.
- **FFmpeg licensing:** if FFmpeg is bundled, it must be an **LGPL build** (no `--enable-gpl`, no `--enable-nonfree`, so no `libfdk_aac`). Ship its licence and a link to the exact source/config used. `aac_at` and `alac` are fine in an LGPL build. **Builder's call for the GitHub release:** bundle an LGPL universal (arm64 + x86_64) `ffmpeg` + `ffprobe` built by a reproducible script in the repo (`scripts/build-ffmpeg.sh`, with `--enable-audiotoolbox`), signed inside the app bundle, so users don't need Homebrew. During development, a Homebrew FFmpeg is accepted as a fallback.
- **Discogs:** follow the Discogs API Terms of Use and its branding/attribution requirements (e.g. a "Data provided by Discogs" credit in About/Library). Use a User-Agent that names the app and links to the repo.
- **Repo hygiene:** `README.md` (what it does, screenshots, hardware needed: phono preamp + line-in or USB interface, Discogs token + `Digitized` field setup, iPod notes), `CONTRIBUTING.md`, issue templates, GitHub Actions CI (build + unit tests on macOS runner), semantic version tags, `CHANGELOG.md`.
- **Localisation-ready:** use String Catalogs from the start. English first; the owner may add Greek.
- **Release (owner's decision: GitHub only):** signed with Developer ID, **notarized**, stapled `.dmg` attached to a GitHub Release. Not sandboxed; no Mac App Store. Notarization needs an Apple Developer Program membership. If the owner doesn't have one, publish an unsigned/ad-hoc build and document the "right-click → Open" first-launch step in the README. Ask the owner which applies before Milestone 8. **Owner's decision (2026-12-10): no Apple Developer Program membership; 1.0 ships ad-hoc signed, not notarized, with the first-launch steps in the README.**
- **Updates (optional):** Sparkle for in-app update checks against GitHub Releases. Ask the owner before adding it.

Add a final **Milestone 8 — Publish:** licence files, README with screenshots, CI green, notarized DMG, GitHub Release.

## 11. References
- Apple Human Interface Guidelines (macOS): https://developer.apple.com/design/human-interface-guidelines/
- Notarizing macOS software: https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution
- FFmpeg licence & legal: https://ffmpeg.org/legal.html
- Discogs API: https://www.discogs.com/developers (auth, collection, fields, rate limits)
- FFmpeg AAC encoding guide (aac_at, native aac): https://trac.ffmpeg.org/wiki/Encode/AAC
- FFmpeg metadata/chapters (`-map_chapters`): https://ffmpeg.org/ffmpeg-formats.html#Metadata-1
- iPod AAC / PNS note: https://wiki.archlinux.org/title/IPod
- iPod-compatible audiobook (m4b) creation: https://wiki.archlinux.org/title/Audiobook
- mp4v2 `mp4chaps` (QuickTime chapter conversion)
- VinylFlow (behavioural reference, MIT): https://github.com/olimic1000/vinylflow
