# Third-party notices

Discothēcē for Mac is MIT-licensed (see `LICENSE`). The app bundles or uses the following.

## FFmpeg (bundled in release builds)

`ffmpeg` and `ffprobe` inside `Discothēcē.app/Contents/MacOS/` are FFmpeg 9.1, licensed under the
**GNU Lesser General Public License v2.1 or later**. They are built by `scripts/build-ffmpeg.sh`
in this repository from the unmodified source at <https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz>
(SHA-256 `1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433`), with no GPL or
non-free components. The exact configure line and the licence text ship in the app at
`Contents/Resources/FFmpeg/` (`BUILD-INFO.txt`, `COPYING.LGPLv2.1`).

FFmpeg runs as a separate program; you can replace the bundled copies with your own build.
FFmpeg is a trademark of Fabrice Bellard. <https://ffmpeg.org/legal.html>

## Fonts

Licensed under the SIL Open Font License 1.1; the licence ships in the app at
`Contents/Resources/Fonts/OFL.txt`.

- **Fraunces**: Copyright 2020 The Fraunces Project Authors. <https://github.com/undercasetype/Fraunces>
- **IBM Plex Mono**: Copyright 2017 IBM Corp. <https://github.com/IBM/plex>

## Discogs

Collection data, release data and cover images come from the Discogs API under the
[Discogs API Terms of Use](https://support.discogs.com/hc/articles/360009334593). Data provided by
Discogs. Discothēcē is not affiliated with, sponsored or endorsed by Discogs.

## Apple

Apple, Apple Music, iPod and Mac are trademarks of Apple Inc. Discothēcē is not affiliated with Apple.
