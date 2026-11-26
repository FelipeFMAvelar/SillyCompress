#!/bin/bash
# Builds SillyCompress.app with ffmpeg and ffprobe embedded, so the app
# works on any M-series Mac without Homebrew or any other install.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/SillyCompress.app"
CONTENTS="$APP/Contents"
FW="$CONTENTS/Frameworks"

echo "==> Building SwiftUI app"
swift build -c release --package-path "$DIR" >/dev/null

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$FW"
cp "$DIR/.build/release/SillyCompress" "$CONTENTS/MacOS/SillyCompress"
chmod 755 "$CONTENTS/MacOS/SillyCompress"

# Render the hand-written SVG into a PNG, then build a macOS .icns.
# Everything is code-driven; no external image service or generator.
echo "==> Generating app icon from icon.svg"
ICON_TMP="$(mktemp -d)"
qlmanage -r cache >/dev/null 2>&1 || true
qlmanage -t -s 1024 -o "$ICON_TMP" "$DIR/icon.svg" >/dev/null 2>&1
RAW_ICON="$ICON_TMP/icon.svg.png"
ICON_SRC="$ICON_TMP/Logo.png"
if [ -f "$RAW_ICON" ]; then
  swift "$DIR/render_icon.swift" "$RAW_ICON" "$ICON_SRC"
  cp "$ICON_SRC" "$DIR/icon-source.png"
  cp "$ICON_SRC" "$CONTENTS/Resources/Logo.png"
  ICONSET="$DIR/icon.iconset"
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  for size in 16 32 64 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$CONTENTS/Resources/AppIcon.icns"
fi
rm -rf "$ICON_TMP"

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

echo "==> Copying ffmpeg + ffprobe into the app"
for tool in ffmpeg ffprobe; do
  src="$(resolve "/opt/homebrew/bin/$tool")"
  cp "$src" "$FW/$tool"
  chmod 755 "$FW/$tool"
done

# Recursively copy every Homebrew dylib the tools depend on.
collect_deps() {
  local bin="$1"
  local dep name
  while IFS= read -r dep; do
    [ -z "$dep" ] && continue
    case "$dep" in
      /opt/homebrew/*|/usr/local/*)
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
collect_deps "$FW/ffmpeg"
collect_deps "$FW/ffprobe"

# Rewrite every absolute Homebrew install name to @loader_path so the
# bundled binaries find their neighbours wherever the app is moved.
echo "==> Rewriting dylib paths"
for bin in "$FW/ffmpeg" "$FW/ffprobe" "$FW/"*.dylib; do
  [ -e "$bin" ] || continue
  name="$(basename "$bin")"
  case "$bin" in
    *.dylib) install_name_tool -id "@loader_path/$name" "$bin" 2>/dev/null || true ;;
  esac
  while IFS= read -r dep; do
    case "$dep" in
      /opt/homebrew/*|/usr/local/*)
        install_name_tool -change "$dep" "@loader_path/$(basename "$dep")" "$bin" 2>/dev/null || true
        ;;
    esac
  done < <(otool -L "$bin" | tail -n +2 | awk '{print $1}')
done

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
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Signing"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "==> Verifying bundled ffmpeg"
"$FW/ffmpeg" -hide_banner -version | head -1

echo
echo "Done: $APP"
du -sh "$APP" | awk '{print "App size: " $1}'
