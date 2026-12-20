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

# Compile the layered Icon Composer source into Assets.car (macOS 26+
# appearance variants: default, dark, clear and tinted) plus a fallback
# AppIcon.icns, then export the flattened default appearance as the PNG
# used in the app header and README. Everything is code-driven; no
# external image service or generator.
echo "==> Compiling app icon from AppIcon.icon"
ICON_TMP="$(mktemp -d)"
ICON_BUNDLE="$DIR/AppIcon.icon"
xcrun --sdk macosx actool --compile "$ICON_TMP" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon \
  --output-partial-info-plist "$ICON_TMP/partial.plist" "$ICON_BUNDLE" >/dev/null
if [ ! -f "$ICON_TMP/Assets.car" ] || [ ! -f "$ICON_TMP/AppIcon.icns" ]; then
  echo "error: actool could not compile $ICON_BUNDLE" >&2
  rm -rf "$ICON_TMP"
  exit 1
fi
cp "$ICON_TMP/Assets.car" "$CONTENTS/Resources/Assets.car"
cp "$ICON_TMP/AppIcon.icns" "$CONTENTS/Resources/AppIcon.icns"

ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
[ -x "$ICTOOL" ] || ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
if [ -x "$ICTOOL" ]; then
  "$ICTOOL" "$ICON_BUNDLE" --export-image \
    --output-file "$CONTENTS/Resources/Logo.png" \
    --platform macOS --rendition Default \
    --width 1024 --height 1024 --scale 1 >/dev/null
  cp "$CONTENTS/Resources/Logo.png" "$DIR/icon-source.png"
else
  echo "warning: Icon Composer's ictool not found; skipping flat Logo.png export" >&2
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
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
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
