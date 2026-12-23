#!/usr/bin/env bash
# Builds SillyCompress from Blood source.
#
#   ./build.sh                 # release build
#   ./build.sh --dev           # debug/dev build
#   ./build.sh --out PATH      # custom binary output path
#
# On macOS this assembles a self-contained SillyCompress.app bundle with
# ffmpeg/ffprobe (and their dylibs) when available. On Linux it builds
# ./SillyCompress and, when ffmpeg/ffprobe are on PATH, stages a runnable
# dist/ folder containing the binary and both tools.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENTRY="silly.app.main"
MODE="--release"
OUT=""
EXTRA=()

usage() {
  cat <<EOF
Usage: ./build.sh [options] [-- blood-build-args...]

Options:
  --dev           Build a debug/dev binary instead of release
  --release       Build a release binary (default)
  -o, --out PATH  Write the binary to PATH (default: SillyCompress)
  -h, --help      Show this help

Any remaining arguments after -- are passed through to 'blood build'.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dev) MODE="--dev"; shift ;;
    --release) MODE="--release"; shift ;;
    -o|--out)
      [ $# -ge 2 ] || { echo "error: $1 needs a path" >&2; exit 2; }
      OUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; EXTRA+=("$@"); break ;;
    *) EXTRA+=("$1"); shift ;;
  esac
done

if [ -z "$OUT" ]; then
  OUT="$DIR/SillyCompress"
fi
case "$OUT" in
  /*) ;;
  *) OUT="$DIR/$OUT" ;;
esac

# Resolve a symlink chain (macOS readlink has no -f).
resolve() {
  local p="$1"
  while [ -L "$p" ]; do
    local target
    target="$(readlink "$p")"
    case "$target" in
      /*) p="$target" ;;
      *) p="$(dirname "$p")/$target" ;;
    esac
  done
  printf '%s' "$p"
}

# Locate a media tool for bundling: explicit env override, Homebrew (macOS),
# then PATH.
find_tool() {
  local name="$1" override candidate
  case "$name" in
    ffmpeg) override="${SILLY_FFMPEG:-}" ;;
    ffprobe) override="${SILLY_FFPROBE:-}" ;;
    *) override="" ;;
  esac
  if [ -n "$override" ] && [ -x "$override" ]; then
    resolve "$override"
    return 0
  fi
  for candidate in "/opt/homebrew/bin/$name" "/usr/local/bin/$name"; do
    if [ -x "$candidate" ]; then
      resolve "$candidate"
      return 0
    fi
  done
  candidate="$(command -v "$name" 2>/dev/null || true)"
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    resolve "$candidate"
    return 0
  fi
  return 1
}

# Maximum-performance release defaults.
#   - Full LTO across every Blood shard (set BLOOD_LTO=thin/off to override).
#   - Use a locally trained PGO profile (.pgo/silly.profdata) when present.
#   - Tune for Apple M-series cores on Linux/aarch64, where Clang's `native`
#     resolves to a weaker generic target; other hosts stay at their baseline
#     unless BLOOD_CPU is set explicitly.
if [ "$MODE" = "--release" ]; then
  export BLOOD_LTO="${BLOOD_LTO:-full}"
  if [ -z "${BLOOD_CPU:-}" ] && [ "$(uname -s)" = "Linux" ] && [ "$(uname -m)" = "aarch64" ] &&
     grep -qi "model name[[:space:]]*: Apple M5" /proc/cpuinfo 2>/dev/null; then
    export BLOOD_CPU="-march=armv8.6-a+dotprod+lse+i8mm+bf16+sha3+aes+sha2+crc"
  fi
  pgo_requested=0
  for arg in ${EXTRA[@]+"${EXTRA[@]}"}; do
    case "$arg" in
      --pgo|--pgo=*) pgo_requested=1 ;;
    esac
  done
  if [ "$pgo_requested" = 0 ] && [ -z "${BLOOD_PGO_USE:-}" ] && [ -z "${BLOOD_PGO_GENERATE:-}" ] &&
     [ -f "$DIR/.pgo/silly.profdata" ]; then
    export BLOOD_PGO_USE="$DIR/.pgo/silly.profdata"
  fi
  pgo_label="off"
  if [ -n "${BLOOD_PGO_USE:-}" ]; then pgo_label="use ${BLOOD_PGO_USE}"; fi
  echo "==> Optimizations: release -O3, LTO=${BLOOD_LTO}, PGO=${pgo_label}, CPU=${BLOOD_CPU:-target baseline}"
fi

echo "==> Building $ENTRY ($MODE)"
mkdir -p "$(dirname "$OUT")"
blood build "$ENTRY" -o "$OUT" "$MODE" ${EXTRA[@]+"${EXTRA[@]}"}
chmod 755 "$OUT"

OS="$(uname -s)"

if [ "$OS" = "Darwin" ]; then
  APP="$DIR/SillyCompress.app"
  CONTENTS="$APP/Contents"
  FW="$CONTENTS/Frameworks"

  echo "==> Assembling SillyCompress.app"
  rm -rf "$APP"
  mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$FW"
  cp "$OUT" "$CONTENTS/MacOS/SillyCompress"
  chmod 755 "$CONTENTS/MacOS/SillyCompress"

  # Compile the layered Icon Composer source when Xcode's actool is present.
  ICON_BUNDLE="$DIR/AppIcon.icon"
  if command -v xcrun >/dev/null 2>&1 && [ -d "$ICON_BUNDLE" ]; then
    ICON_TMP="$(mktemp -d)"
    if xcrun --sdk macosx actool --compile "$ICON_TMP" --platform macosx \
      --minimum-deployment-target 15.0 --app-icon AppIcon \
      --output-partial-info-plist "$ICON_TMP/partial.plist" \
      "$ICON_BUNDLE" >/dev/null 2>&1 &&
      [ -f "$ICON_TMP/Assets.car" ] && [ -f "$ICON_TMP/AppIcon.icns" ]; then
      echo "==> Compiling app icon from AppIcon.icon"
      cp "$ICON_TMP/Assets.car" "$CONTENTS/Resources/Assets.car"
      cp "$ICON_TMP/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"
    else
      echo "warning: actool could not compile AppIcon.icon; continuing without app icon" >&2
    fi

    DEVELOPER_DIR="$(xcode-select -p 2>/dev/null || true)"
    ICTOOL="$DEVELOPER_DIR/../Applications/Icon Composer.app/Contents/Executables/ictool"
    if [ ! -x "$ICTOOL" ]; then
      ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
    fi
    if [ -x "$ICTOOL" ]; then
      "$ICTOOL" "$ICON_BUNDLE" --export-image \
        --output-file "$CONTENTS/Resources/Logo.png" \
        --platform macOS --rendition Default \
        --width 1024 --height 1024 --scale 1 >/dev/null 2>&1 ||
        echo "warning: ictool could not export Logo.png" >&2
    fi
    rm -rf "$ICON_TMP"
  else
    echo "warning: xcrun/actool not available; skipping app icon compilation" >&2
  fi

  echo "==> Bundling ffmpeg + ffprobe"
  BUNDLED_TOOLS=0
  for tool in ffmpeg ffprobe; do
    if src="$(find_tool "$tool")"; then
      cp "$src" "$FW/$tool"
      chmod 755 "$FW/$tool"
      BUNDLED_TOOLS=$((BUNDLED_TOOLS + 1))
    else
      case "$tool" in
        ffmpeg) env_name="SILLY_FFMPEG" ;;
        *) env_name="SILLY_FFPROBE" ;;
      esac
      echo "warning: $tool not found (checked $env_name, Homebrew, PATH); skipping bundle" >&2
    fi
  done

  if [ "$BUNDLED_TOOLS" -gt 0 ] && command -v otool >/dev/null 2>&1; then
    # Recursively copy every Homebrew dylib the tools depend on.
    collect_deps() {
      local bin="$1"
      local dep name
      while IFS= read -r dep; do
        [ -z "$dep" ] && continue
        case "$dep" in
          /usr/lib/*|/System/Library/*|/System/Library/Frameworks/*) ;;
          /*)
            [ -f "$dep" ] || continue
            name="$(basename "$dep")"
            if [ ! -e "$FW/$name" ]; then
              cp "$dep" "$FW/$name"
              chmod u+w "$FW/$name"
              collect_deps "$FW/$name"
            fi
            ;;
        esac
      done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}')
    }

    echo "==> Collecting dylibs"
    [ -x "$FW/ffmpeg" ] && collect_deps "$FW/ffmpeg"
    [ -x "$FW/ffprobe" ] && collect_deps "$FW/ffprobe"

    if command -v install_name_tool >/dev/null 2>&1; then
      echo "==> Rewriting dylib paths"
      for bin in "$FW/ffmpeg" "$FW/ffprobe" "$FW/"*.dylib; do
        [ -e "$bin" ] || continue
        name="$(basename "$bin")"
        case "$bin" in
          *.dylib) install_name_tool -id "@loader_path/$name" "$bin" 2>/dev/null || true ;;
        esac
        while IFS= read -r dep; do
          case "$dep" in
            /usr/lib/*|/System/Library/*|/System/Library/Frameworks/*|@*) ;;
            /*)
              dep_name="$(basename "$dep")"
              if [ -e "$FW/$dep_name" ]; then
                install_name_tool -change "$dep" "@loader_path/$dep_name" "$bin" 2>/dev/null || true
              fi
              ;;
          esac
        done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}')
      done
    else
      echo "warning: install_name_tool not found; bundled dylibs keep their original paths" >&2
    fi
  fi

  cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>SillyCompress</string>
    <key>CFBundleDisplayName</key>
    <string>SillyCompress</string>
    <key>CFBundleIdentifier</key>
    <string>com.silly.compress</string>
    <key>CFBundleExecutable</key>
    <string>SillyCompress</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

  if command -v codesign >/dev/null 2>&1; then
    echo "==> Signing"
    codesign --force --deep --sign - "$APP" >/dev/null 2>&1 ||
      echo "warning: ad-hoc codesign failed; app may need signing before launch" >&2
  fi

  if [ -x "$FW/ffmpeg" ] && [ "$BUNDLED_TOOLS" -eq 2 ]; then
    echo "==> Verifying bundled ffmpeg"
    "$FW/ffmpeg" -hide_banner -version | head -1 || true
  fi

  echo
  echo "Done: $APP"
  echo "Binary: $OUT"
  du -sh "$APP" | awk '{print "App size: " $1}'
elif [ "$OS" = "Linux" ]; then
  DIST="$DIR/dist"
  echo "==> Staging $DIST"
  mkdir -p "$DIST"
  DIST_BIN="$DIST/$(basename "$OUT")"
  if [ ! "$OUT" -ef "$DIST_BIN" ]; then
    cp -f "$OUT" "$DIST_BIN"
  fi
  chmod 755 "$DIST_BIN"

  for tool in ffmpeg ffprobe; do
    if src="$(find_tool "$tool")"; then
      cp -f "$src" "$DIST/$tool"
      chmod 755 "$DIST/$tool"
    else
      case "$tool" in
        ffmpeg) env_name="SILLY_FFMPEG" ;;
        *) env_name="SILLY_FFPROBE" ;;
      esac
      echo "warning: $tool not found on PATH; copy it beside the binary or set $env_name at runtime" >&2
    fi
  done

  echo
  echo "Done: $OUT"
  echo "Staged: $DIST (binary + tools found on PATH)"
else
  echo "warning: unsupported OS '$OS'; built binary only (no app bundle/dist staging)" >&2
  echo "Done: $OUT"
fi
