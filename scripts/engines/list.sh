# The engines shipped in Forma.app/Contents/Helpers (sourced, zsh). EngineLocator.embeddable holds the same names, but
# for vtracer, which Vectorizer finds itself.
ENGINES=(vtracer ffmpeg ffprobe magick cwebp cjxl whisper-cli)
engine_script() {
  case $1 in
    vtracer) echo build-vtracer.sh ;;
    ffmpeg|ffprobe) echo build-ffmpeg.sh ;;
    whisper-cli) echo build-whisper.sh ;;
    *) echo build-imagemagick.sh ;;
  esac
}
