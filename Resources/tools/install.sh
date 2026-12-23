#!/bin/bash
# Installs optional tools for Nexus agents into Nexus's own folder. Nothing else
# on the Mac is changed, and no admin password is needed.
#
#   install.sh browser   Playwright, so agents can use a web browser
#   install.sh video     HyperFrames, FFmpeg and a natural voice (Kokoro)
#   install.sh smooth    RIFE, which makes video motion smoother
#   install.sh all       everything
#   install.sh remove <browser|video|smooth>
#
# Every download is pinned to a version and checked before it is used.
set -euo pipefail
umask 022

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOLS="${NEXUS_TOOLS_DIR:-$HOME/Library/Application Support/Nexus/tools}"
BIN="$TOOLS/bin"
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

REVISION=1   # raise when a pinned version below changes; also in AgentTools.swift
NODE=26.15.1
UV=0.14.0
case "$(uname -m)" in
  arm64)
    NODE_ARCH=arm64; UV_ARCH=aarch64
    NODE_SHA=61736b6519adcc3142aba5a7cffe0763cd750f96b58a27ea4c95f109d9fe6515
    UV_SHA=9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1
    FFMPEG_SHA=6be74d6f449889c2e87a75873894f8520cad56c08ac76f2a628d85b0519daaca ;;
  x86_64)
    NODE_ARCH=x64; UV_ARCH=x86_64
    NODE_SHA=e03baed9ebdf74d98987bff133984d3546458ace517fe6669c6e995ff0c61a32
    UV_SHA=07fdb9ee2c47f75a690aa112499a47795d16f4d4c6003e1fb039d129a7f75f45
    FFMPEG_SHA=a12354fce7eb62361473bbe10d53a1893695babd35869ec8e92e5dfea8d0440b ;;
  *) echo "ERROR Unsupported Mac: $(uname -m)"; exit 1 ;;
esac
RIFE_NAME=rife-ncnn-vulkan-20221029-macos
RIFE_SHA=4a63a1f3c9c715773c57d2ee51df1b315ed20cd6c63103e45c483ecc4400b595

mkdir -p "$BIN"
LOCK="$TOOLS/.installing"
if ! mkdir "$LOCK" 2>/dev/null; then
  if kill -0 "$(cat "$LOCK/pid" 2>/dev/null)" 2>/dev/null; then echo "ERROR Another install is already running."; exit 1; fi
  rm -rf "$LOCK"; mkdir "$LOCK"
fi
echo $$ > "$LOCK/pid"
WORK="$(mktemp -d "$TOOLS/.work.XXXXXX")"
trap 'rm -rf "$WORK" "$LOCK"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; exit 143' TERM INT

step() { echo "STEP $*"; }
fail() { echo "ERROR $*"; exit 1; }

# fetch <url> <sha256> <file>: in the background, so Stop works mid-download
fetch() {
  curl --fail --location --silent --show-error --proto '=https' --retry 3 -o "$3" "$1" &
  wait $! || fail "Download failed. Check your internet connection and try again."
  [ "$(shasum -a 256 "$3" | cut -d' ' -f1)" = "$2" ] || fail "A download didn't match its expected fingerprint, so it was not used: $1"
}

# swap <new> <destination>
swap() { rm -rf "$2"; mv "$1" "$2"; }

# wrapper <name>: reads the script from stdin
wrapper() { cat > "$WORK/w"; chmod 755 "$WORK/w"; mv "$WORK/w" "$BIN/$1"; }

node_ready() {
  [ "$("$TOOLS/node/bin/node" --version 2>/dev/null || true)" = "v$NODE" ] && return
  step "Downloading Node.js"
  fetch "https://nodejs.org/dist/v$NODE/node-v$NODE-darwin-$NODE_ARCH.tar.gz" "$NODE_SHA" "$WORK/node.tgz"
  mkdir "$WORK/node"; tar -xzf "$WORK/node.tgz" -C "$WORK/node" --strip-components 1
  swap "$WORK/node" "$TOOLS/node"
}

# packages <folder>: installs exactly what the bundled lock file lists. Install
# scripts are off; the few that matter are run by name below.
packages() {
  mkdir "$WORK/$1"; cp "$HERE/$1/package.json" "$HERE/$1/package-lock.json" "$WORK/$1/"
  (cd "$WORK/$1" && PATH="$TOOLS/node/bin:$PATH" npm_config_cache="$WORK/npm" npm ci --ignore-scripts --no-audit --no-fund --loglevel=error) || fail "Could not install the $1 packages."
}

install_browser() {
  node_ready
  step "Installing Playwright"
  packages browser
  swap "$WORK/browser" "$TOOLS/browser"
  wrapper playwright-cli <<'W'
#!/bin/bash
T="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$T/node/bin:$PATH"
if [ ! -d "/Applications/Google Chrome.app" ] && [ ! -d "$HOME/Applications/Google Chrome.app" ]; then
  export PLAYWRIGHT_MCP_BROWSER="${PLAYWRIGHT_MCP_BROWSER:-chromium}"
fi
exec "$T/node/bin/node" "$T/browser/node_modules/@playwright/cli/playwright-cli.js" "$@"
W
  if [ ! -d "/Applications/Google Chrome.app" ] && [ ! -d "$HOME/Applications/Google Chrome.app" ]; then
    step "Getting a browser"
    "$BIN/playwright-cli" install-browser chromium >/dev/null 2>&1 || fail "Could not download a browser. Check your internet connection and try again."
  fi
  echo "$REVISION" > "$TOOLS/browser/.ready"
}

install_video() {
  node_ready
  step "Installing HyperFrames"
  packages video
  (cd "$WORK/video/node_modules/esbuild" && "$TOOLS/node/bin/node" install.js) || fail "Could not set up HyperFrames."

  step "Downloading FFmpeg"
  fetch "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.0/ffmpeg-darwin-$NODE_ARCH.gz" "$FFMPEG_SHA" "$WORK/ffmpeg.gz"
  gunzip "$WORK/ffmpeg.gz"; chmod 755 "$WORK/ffmpeg"
  mv "$WORK/ffmpeg" "$WORK/video/ffmpeg"
  cp "$WORK/video/node_modules/@ffprobe-installer/darwin-$NODE_ARCH/ffprobe" "$WORK/video/ffprobe"; chmod 755 "$WORK/video/ffprobe"

  swap "$WORK/video" "$TOOLS/video"
  ln -sf ../video/ffmpeg "$BIN/ffmpeg"; ln -sf ../video/ffprobe "$BIN/ffprobe"
  wrapper hyperframes <<'W'
#!/bin/bash
T="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$T/node/bin:$T/bin:$PATH"
export HYPERFRAMES_NO_UPDATE_CHECK=1
# Off unless you choose otherwise: usage reporting, and adding skills to your
# own Claude and Codex folders.
export HYPERFRAMES_NO_TELEMETRY="${HYPERFRAMES_NO_TELEMETRY-1}" HYPERFRAMES_SKIP_SKILLS="${HYPERFRAMES_SKIP_SKILLS-1}"
[ -x "$T/voice/bin/python" ] && export HYPERFRAMES_PYTHON="${HYPERFRAMES_PYTHON:-$T/voice/bin/python}"
exec "$T/node/bin/node" "$T/video/node_modules/hyperframes/bin/hyperframes.mjs" "$@"
W

  step "Getting the video renderer"
  "$BIN/hyperframes" browser ensure >/dev/null 2>&1 || echo "NOTE The renderer will be downloaded the first time a video is made."

  step "Installing the voice"
  install_voice || echo "NOTE The natural voice couldn't be installed. Video still works; run this again to retry."
  echo "$REVISION" > "$TOOLS/video/.ready"
}

install_voice() (
  set -e
  fetch "https://github.com/astral-sh/uv/releases/download/$UV/uv-$UV_ARCH-apple-darwin.tar.gz" "$UV_SHA" "$WORK/uv.tgz"
  mkdir "$WORK/uv"; tar -xzf "$WORK/uv.tgz" -C "$WORK/uv" --strip-components 1
  export UV_NO_CONFIG=1 UV_CACHE_DIR="$WORK/uvcache" UV_PYTHON_INSTALL_DIR="$TOOLS/python"
  # Built in place: a Python environment can't be moved afterwards.
  rm -rf "$TOOLS/voice"
  "$WORK/uv/uv" venv --quiet --managed-python --python 3.12 "$TOOLS/voice" &&
    "$WORK/uv/uv" pip install --quiet --python "$TOOLS/voice/bin/python" --require-hashes --only-binary :all: -r "$HERE/voice.txt" &&
    "$TOOLS/voice/bin/python" -c 'import kokoro_onnx, soundfile' || { rm -rf "$TOOLS/voice"; exit 1; }
)

install_smooth() {
  step "Downloading RIFE (437 MB)"
  fetch "https://github.com/nihui/rife-ncnn-vulkan/releases/download/20221029/$RIFE_NAME.zip" "$RIFE_SHA" "$WORK/rife.zip"
  unzip -q "$WORK/rife.zip" "$RIFE_NAME/LICENSE" "$RIFE_NAME/rife-ncnn-vulkan" "$RIFE_NAME/rife-v4.6/*" "$RIFE_NAME/rife-anime/*" -d "$WORK"
  chmod 755 "$WORK/$RIFE_NAME/rife-ncnn-vulkan"
  swap "$WORK/$RIFE_NAME" "$TOOLS/smooth"
  wrapper rife <<'W'
#!/bin/bash
# Uses the general model unless you pass -m rife-anime.
T="$(cd "$(dirname "$0")/.." && pwd)"
case " $* " in *" -m "*) ;; *) set -- "$@" -m rife-v4.6 ;; esac
exec "$T/smooth/rife-ncnn-vulkan" "$@"
W
  echo "$REVISION" > "$TOOLS/smooth/.ready"
}

remove() {
  case "$1" in
    browser) rm -rf "$TOOLS/browser" "$BIN/playwright-cli" ;;
    video) rm -rf "$TOOLS/video" "$TOOLS/voice" "$TOOLS/python" "$BIN/hyperframes" "$BIN/ffmpeg" "$BIN/ffprobe" ;;
    smooth) rm -rf "$TOOLS/smooth" "$BIN/rife" ;;
    *) fail "Unknown tool: $1" ;;
  esac
  if [ ! -d "$TOOLS/browser" ] && [ ! -d "$TOOLS/video" ]; then rm -rf "$TOOLS/node"; fi
}

case "${1:-}" in
  browser|video|smooth) "install_$1" ;;
  all) install_browser; install_video; install_smooth ;;
  remove) remove "${2:-}" ;;
  *) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
echo "DONE"
