#!/bin/bash
#
#  build_wallpaper.sh — builds "3D Matrix Wallpaper.app" (universal: Apple
#  Silicon + Intel), a menu-bar app that runs the same MatrixRenderer as a
#  live desktop wallpaper instead of behind the lock screen.
#
#  Requires only the Xcode Command Line Tools:
#      xcode-select --install
#  Full Xcode is not needed.
#
#  Usage:
#      ./build_wallpaper.sh              build only
#      ./build_wallpaper.sh install      build, install to /Applications, launch it
#

# Note: no `-u`. macOS still ships bash 3.2, where referencing an empty array
# under `set -u` is an error — and this script deliberately works with arrays
# that may end up empty.
set -eo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/Sources"
WSRC="$HERE/Sources/Wallpaper"
BUILD="$HERE/build-wallpaper"
NAME="3D Matrix Wallpaper"
EXEC="MatrixWallpaper"
APP="$BUILD/$NAME.app"
DEPLOY="11.0"

# ---------------------------------------------------------------- checks

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "error: Swift compiler not found."
  echo "       Install the Command Line Tools with:  xcode-select --install"
  exit 1
fi

SDK="$(xcrun --sdk macosx --show-sdk-path)"
TOOLCHAIN_SWIFT_LIB="$(dirname "$(xcrun --find swiftc)")/../lib/swift/macosx"

echo "==> SDK: $SDK"

rm -rf "$BUILD"
mkdir -p "$BUILD"

# ------------------------------------------------------------ shaders

# Same rationale as build.sh: the offline `metal` compiler needs full Xcode.
# When it's missing, ship Shaders.metal and compile at launch with the Metal
# compiler built into macOS itself.
HAVE_METALLIB=0
if xcrun -sdk macosx --find metal >/dev/null 2>&1; then
  echo "==> Compiling Metal shaders ahead of time"
  xcrun -sdk macosx metal -O -c "$SRC/Shaders.metal" -o "$BUILD/Shaders.air"
  xcrun -sdk macosx metallib "$BUILD/Shaders.air" -o "$BUILD/default.metallib"
  HAVE_METALLIB=1
else
  echo "==> Metal offline compiler not found — shaders will compile at launch"
  echo "    (that tool comes with full Xcode; it is not needed for this build)"
fi

# -------------------------------------------------------------- swift

# Shares Settings/GlyphAtlas/MatrixRenderer/ConfigureSheet with the screen
# saver target. MatrixSaverView.swift is deliberately left out — it's a
# ScreenSaverView subclass with nothing to do here.
SWIFT_SOURCES=(
  "$SRC/Settings.swift"
  "$SRC/GlyphAtlas.swift"
  "$SRC/MatrixRenderer.swift"
  "$SRC/ConfigureSheet.swift"
  "$WSRC/MatrixWallpaperView.swift"
  "$WSRC/WallpaperWindow.swift"
  "$WSRC/AppDelegate.swift"
  "$WSRC/main.swift"
)

FRAMEWORKS=(-framework AppKit -framework Foundation -framework Metal
            -framework QuartzCore -framework CoreGraphics -framework CoreText
            -framework ScreenSaver -framework ServiceManagement)

SLICES=()
SKIPPED=()

# Best-effort per architecture — see build.sh for why a toolchain can only
# produce a slice it has matching Swift runtime support libraries for.
ARCHS="${ARCHS:-arm64 x86_64}"

for ARCH in $ARCHS; do
  TARGET="$ARCH-apple-macos$DEPLOY"
  echo "==> Compiling + linking Swift for $ARCH"

  if ! swiftc -O -wmo -target "$TARGET" -sdk "$SDK" \
         -module-name MatrixWallpaper \
         -emit-executable -o "$BUILD/$ARCH.exec" \
         -L"$SDK/usr/lib/swift" \
         -L"$TOOLCHAIN_SWIFT_LIB" \
         "${FRAMEWORKS[@]}" \
         "${SWIFT_SOURCES[@]}" 2>"$BUILD/$ARCH.log"; then
    if grep -q "swiftCompatibility" "$BUILD/$ARCH.log" 2>/dev/null; then
      echo "    skipping $ARCH — this toolchain has no $ARCH Swift compatibility"
      echo "    libraries (they are host-architecture only). Not a problem with"
      echo "    the source; build on an $ARCH Mac if you need that slice."
    else
      echo "    build failed for $ARCH:"
      sed 's/^/      /' "$BUILD/$ARCH.log" | grep -v SwiftUICore | head -30
    fi
    SKIPPED+=("$ARCH")
    continue
  fi
  grep -E "warning:|error:" "$BUILD/$ARCH.log" 2>/dev/null \
    | grep -v "SwiftUICore" | sed 's/^/    /' | head -8 || true

  SLICES+=("$BUILD/$ARCH.exec")
done

if [[ ${#SLICES[@]} -eq 0 ]]; then
  echo ""
  echo "error: no architecture could be built. See the logs in $BUILD/."
  exit 1
fi

echo "==> Creating binary"
lipo -create "${SLICES[@]}" -output "$BUILD/$EXEC"
lipo -info "$BUILD/$EXEC"

# ------------------------------------------------------------- bundle

echo "==> Assembling $NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$HERE/Resources/Wallpaper-Info.plist" "$APP/Contents/Info.plist"
cp "$BUILD/$EXEC"                         "$APP/Contents/MacOS/$EXEC"
chmod +x "$APP/Contents/MacOS/$EXEC"

cp "$SRC/Shaders.metal" "$APP/Contents/Resources/Shaders.metal"
if [[ "$HAVE_METALLIB" == "1" ]]; then
  cp "$BUILD/default.metallib" "$APP/Contents/Resources/default.metallib"
fi

echo "==> Signing (ad-hoc)"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --verbose "$APP" 2>&1 | sed 's/^/    /'

echo ""
echo "Built: $APP"
if [[ ${#SKIPPED[@]} -gt 0 ]]; then
  echo "Note:  skipped architecture(s): ${SKIPPED[*]} — see above. The app will"
  echo "       run natively on this Mac regardless."
fi

# ------------------------------------------------------------ install

if [[ "${1:-}" == "install" ]]; then
  DEST="/Applications"
  rm -rf "$DEST/$NAME.app"
  cp -R "$APP" "$DEST/"
  echo "Installed to: $DEST/$NAME.app"
  open "$DEST/$NAME.app"
  echo ""
  echo "Running from the menu bar. Click its icon for Options, Pause, and Launch at Login."
fi
