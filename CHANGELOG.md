# Changelog

All notable changes to this project are listed here. Versions follow [Semantic Versioning](https://semver.org).

## 1.0.0 — unreleased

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
