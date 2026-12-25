# Third-party engines in Forma.app

Forma.app holds command-line engines in `Contents/Helpers`, run as separate programs. Their licence texts are in
`Contents/Resources/Licenses`. They are built from the sources below, unmodified except where noted, by
`scripts/build-ffmpeg.sh`, `scripts/build-imagemagick.sh`, `scripts/build-whisper.sh` and `scripts/build-vtracer.sh`. Versions and
commits are pinned in `scripts/engines/sources.txt` (`build-vtracer.sh` for vtracer).

| Component | Version | Licence | In | Source |
|---|---|---|---|---|
| ffmpeg | n8.1.4 (`b591b1fc0f69`) | LGPL-2.1-or-later | ffmpeg, ffprobe | [github.com](https://github.com/FFmpeg/FFmpeg) |
| lame | 3.100 (archive) | LGPL-2.0-or-later | ffmpeg, ffprobe | [downloads.sourceforge.net](https://downloads.sourceforge.net/project/lame/lame/3.100/lame-3.100.tar.gz) |
| fribidi | v1.0.18 (`15393e4937aa`) | LGPL-2.1-or-later | ffmpeg, ffprobe | [github.com](https://github.com/fribidi/fribidi) |
| libass | 0.17.5 (`4a05d8127f52`) | ISC | ffmpeg, ffprobe | [github.com](https://github.com/libass/libass) |
| harfbuzz | 14.6.0 (`c7a7457b7385`) | MIT | ffmpeg, ffprobe | [github.com](https://github.com/harfbuzz/harfbuzz) |
| freetype | VER-2-14-3 (`0a0221a1347e`) | FTL | ffmpeg, ffprobe, magick | [github.com](https://github.com/freetype/freetype) |
| opus | v1.6.1 (`22244de5a79b`) | BSD-3-Clause | ffmpeg, ffprobe | [github.com](https://github.com/xiph/opus) |
| ogg | v1.3.6 (`be05b13e98b0`) | BSD-3-Clause | ffmpeg, ffprobe | [github.com](https://github.com/xiph/ogg) |
| vorbis | v1.3.7 (`0657aee69dec`) | BSD-3-Clause | ffmpeg, ffprobe | [github.com](https://github.com/xiph/vorbis) |
| theora | 1.2.0 (archive) | BSD-3-Clause | ffmpeg, ffprobe | [downloads.xiph.org](https://downloads.xiph.org/releases/theora/libtheora-1.2.0.tar.gz) |
| libvpx | v1.17.0 (`6df3ec345578`) | BSD-3-Clause | ffmpeg, ffprobe | [github.com](https://github.com/webmproject/libvpx) |
| svtav1 | v4.3.0 (`e3d63405f9ba`) | BSD-3-Clause-Clear | ffmpeg, ffprobe | [gitlab.com](https://gitlab.com/AOMediaCodec/SVT-AV1) |
| dav1d | 1.5.5 (`6c7bee685677`) | BSD-2-Clause | ffmpeg, ffprobe | [code.videolan.org](https://code.videolan.org/videolan/dav1d) |
| zimg | release-3.0.6 (`f819b14e8f39`) | WTFPL | ffmpeg, ffprobe | [github.com](https://github.com/sekrit-twc/zimg) |
| libwebp | v1.6.0 (`4fa219123383`) | BSD-3-Clause | ffmpeg, ffprobe, magick, cwebp | [github.com](https://github.com/webmproject/libwebp) |
| imagemagick | 7.1.2-38 (`66f4398441a0`) | ImageMagick | magick | [github.com](https://github.com/ImageMagick/ImageMagick) |
| libjxl | v0.11.2 (`332feb17d173`) | BSD-3-Clause | magick, cjxl | [github.com](https://github.com/libjxl/libjxl) |
| lcms2 | lcms2.19.1 (`21c582a594fe`) | MIT | magick | [github.com](https://github.com/mm2/Little-CMS) |
| libjpeg-turbo | 3.2.2 (`1c00544ba99e`) | IJG/BSD-3-Clause | magick, cwebp, cjxl | [github.com](https://github.com/libjpeg-turbo/libjpeg-turbo) |
| libpng | v1.6.59 (`cd952f49f95b`) | libpng-2.0 | magick, cwebp, cjxl | [github.com](https://github.com/pnggroup/libpng) |
| libtiff | v4.7.2 (`d01a94be176f`) | libtiff | magick, cwebp | [gitlab.com](https://gitlab.com/libtiff/libtiff) |
| whisper | v1.9.6 (`96ec4d9823e9`) | MIT | whisper-cli | [github.com](https://github.com/ggml-org/whisper.cpp) |
| vtracer | 1.0.0 (`f045d9e93ad8`) | MIT | vtracer | [github.com](https://github.com/visioncortex/vtracer) |

libjxl also holds Brotli (MIT), Highway (Apache-2.0 / BSD-3-Clause) and skcms (BSD-3-Clause), at the commits its
repository pins. libxml2, zlib, bzip2 and libiconv are the copies of macOS.

## FFmpeg (LGPL)

- FFmpeg is built **without** `--enable-gpl` and `--enable-nonfree`: x264, x265 and the other GPL parts are absent.
  H.264 and HEVC are encoded by Apple's VideoToolbox. The full configure line is in
  `Contents/Resources/Licenses/ffmpeg-BUILD.txt`, and `ffmpeg -buildconf` prints it.
- FFmpeg, LAME and FriBidi are under the LGPL and linked statically into the `ffmpeg` and `ffprobe` executables. To use
  modified versions: change the pinned sources (or point `ENGINES_WORK` at your own), run `scripts/build-ffmpeg.sh`, and
  rebuild Forma; or replace `ffmpeg` and `ffprobe` in `Contents/Helpers` and sign the app again; or install your own with
  Homebrew and turn on Réglages › Moteurs › « Préférer les outils Homebrew ».
- LAME: one obsolete name (`lame_init_old`) is removed from its export list, as Homebrew does. Nothing else is changed.

## Not included

Ghostscript (AGPL), pngquant and gifsicle (GPL), Pandoc (GPL) and LibreOffice are never shipped in the app. Forma uses them
when they are installed. MozJPEG and oxipng (permissive licences) are not shipped either for now.
