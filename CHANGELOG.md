# Changelog

All notable changes to this project are listed here. Versions follow [Semantic Versioning](https://semver.org).

## 1.0.1 — 2026-12-12

### Changed

- The D in the app icon is bigger: it now fills most of the tile, so it reads better in the Dock and Finder.

### Fixed

- Recording a side again no longer deletes the earlier take when the input drops out mid-side. Discard the interrupted take to go back to the earlier one.
- Two copies of a record (or two pressings with the same name) export to separate folders instead of overwriting each other.
- A cue sheet left by an earlier export is moved to the Trash when the new export doesn't make one, so it can't point at the wrong track times.
- A Digitized date queued while an earlier one was being sent is no longer lost.
- If Discogs can't find the Digitized field, the date waits and the field is looked up again, instead of being dropped as "no longer in your collection".
- Dates waiting for one Discogs account are kept when another account signs in, instead of being dropped.
- The release build no longer carries the folder it was built in (debug symbols are stripped).

## 1.0.0 — 2026-12-11

First public release.

- Discogs sign-in (browser sign-in or personal token, kept in the Keychain) and a cached,
  searchable library with Not digitized / Digitized filters.
- Side-by-side recording at 24-bit/96 kHz from any audio input, with level meter, clipping warning,
  needle-drop trim, run-out detection and automatic stop.
- Track marks suggested from Discogs durations or silence, confirmed in a waveform editor.
- Export to a lossless ALAC master (optional) and an iPod Classic audiobook `.m4b` (AAC 256 kbps,
  chapters, tags, cover, gentle loudness gain), both checked with ffprobe.
- Writes the export date to the Discogs `Digitized` field, with a retry queue.
- Apple Music import, History with re-export and "Regenerate iPod copy from master", cleanup of
  old raw recordings, optional Rockbox `.cue` sheet.
- Bundled LGPL FFmpeg (universal).
