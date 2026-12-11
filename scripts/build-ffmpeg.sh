#!/bin/zsh
# Builds the ffmpeg and ffprobe that ship inside Discothēcē.app (brief §12):
#   - LGPL only: no --enable-gpl, no --enable-nonfree, no external codec libraries;
#   - universal (arm64 + x86_64), macOS 14 or later;
#   - Apple's AudioToolbox enabled for the aac_at encoder the iPod copy uses;
#   - only the parts the app uses, to keep the binaries small.
# Output: build/ffmpeg/universal/{ffmpeg,ffprobe} plus build/ffmpeg/BUILD-INFO.txt, which records
# the exact source and configure line (THIRD_PARTY_NOTICES.md points to it).
#
#   scripts/build-ffmpeg.sh
#
# Needs only the Command Line Tools. The x86_64 half is cross-built without assembly
# optimisations (no nasm needed); audio work barely uses them.
set -euo pipefail
cd "${0:A:h}/.."

VERSION=9.1
URL=https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
MIN_MACOS=14.0

root=build/ffmpeg
src=$root/ffmpeg-$VERSION
mkdir -p $root

tarball=$root/ffmpeg-$VERSION.tar.xz
if [[ ! -f $tarball ]]; then
  echo "Downloading $URL"
  curl -fL --proto '=https' -o $tarball.part $URL
  mv $tarball.part $tarball
fi
echo "$SHA256  $tarball" | shasum -a 256 -c - >/dev/null || { echo "Checksum mismatch for $tarball" >&2; exit 1; }

# What the app needs: reading CAF/WAV takes and M4A masters, joining and resampling, loudness
# measurement, ALAC and AAC encoding, MP4/M4B with chapters and a cover, and ffprobe to check.
components=(
  --disable-everything
  --enable-protocol=file,pipe
  --enable-demuxer=caf,wav,aiff,mov,image2,mjpeg,ffmetadata,png_pipe,jpeg_pipe
  --enable-muxer=caf,wav,ipod,mp4,mov,null,ffmetadata
  --enable-decoder='pcm_*',alac,aac,mjpeg,png
  --enable-encoder=pcm_s16le,pcm_s24le,pcm_f32le,alac,aac,aac_at
  --enable-parser=aac,mjpeg,png
  --enable-filter=abuffer,abuffersink,buffer,buffersink,aformat,format,anull,null,acopy,copy
  --enable-filter=atrim,asetpts,aresample,concat,ebur128,volume,scale
)
common=(
  --disable-autodetect --enable-audiotoolbox
  --disable-doc --disable-ffplay --disable-network --disable-avdevice
  --disable-debug --enable-stripping
  --enable-pic --enable-static --disable-shared
)

build_arch() {
  local arch=$1 out=$root/$arch
  local cflags="-arch $arch -mmacosx-version-min=$MIN_MACOS"
  local extra=()
  if [[ $arch != $(uname -m) ]]; then
    extra+=(--enable-cross-compile --arch=$arch --target-os=darwin)
  fi
  [[ $arch == x86_64 ]] && extra+=(--disable-x86asm)
  rm -rf $root/work-$arch && mkdir -p $root/work-$arch $out
  tar -xf $tarball -C $root/work-$arch
  pushd $root/work-$arch/ffmpeg-$VERSION >/dev/null
  ./configure --prefix=/usr/local --cc="clang -arch $arch" \
    --extra-cflags="$cflags" --extra-ldflags="$cflags" \
    "${common[@]}" "${components[@]}" "${extra[@]}" > ../configure.log || { tail -20 ../configure.log >&2; exit 1; }
  grep -q "^License: LGPL" ../configure.log || { echo "Not an LGPL build ($arch)" >&2; exit 1; }
  make -j"$(sysctl -n hw.ncpu)" ffmpeg ffprobe > ../make.log 2>&1 || { tail -40 ../make.log >&2; exit 1; }
  cp ffmpeg ffprobe "$OLDPWD/$out/"
  cp COPYING.LGPLv2.1 "$OLDPWD/$root/"
  popd >/dev/null
}

for arch in arm64 x86_64; do
  echo "Building FFmpeg $VERSION for $arch"
  build_arch $arch
done

mkdir -p $root/universal
for tool in ffmpeg ffprobe; do
  lipo -create $root/arm64/$tool $root/x86_64/$tool -output $root/universal/$tool
done

{
  echo "FFmpeg $VERSION, built by scripts/build-ffmpeg.sh"
  echo "Source: $URL"
  echo "SHA-256: $SHA256"
  echo "Licence: LGPL v2.1 or later (no GPL or non-free parts)"
  echo
  $root/universal/ffmpeg -hide_banner -version | sed -n '/configuration:/p'
} > $root/BUILD-INFO.txt
rm -rf $root/work-arm64 $root/work-x86_64

lipo -info $root/universal/ffmpeg $root/universal/ffprobe
ls -lh $root/universal
