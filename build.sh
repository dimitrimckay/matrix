#!/bin/bash
#
#  build.sh — builds "3D Matrix Code.saver" (universal: Apple Silicon + Intel)
#
#  Requires only the Xcode Command Line Tools:
#      xcode-select --install
#  Full Xcode is not needed.
#
#  Usage:
#      ./build.sh              build only
#      ./build.sh install      build, then install to ~/Library/Screen Savers
#

# Note: no `-u`. macOS still ships bash 3.2, where referencing an empty array
# under `set -u` is an error — and this script deliberately works with arrays
# that may end up empty.
set -eo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="$HERE/Sources"
BUILD="$HERE/build"
NAME="3D Matrix Code"
EXEC="MatrixSaver"
SAVER="$BUILD/$NAME.saver"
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

# The offline `metal` compiler ships with full Xcode, NOT with the Command
# Line Tools. It's optional here: if it's missing we ship the shader source in
# the bundle and compile it at launch using the Metal compiler built into
# macOS. Same result, no Xcode required.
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

SWIFT_SOURCES=(
  "$SRC/Settings.swift"
  "$SRC/GlyphAtlas.swift"
  "$SRC/MatrixRenderer.swift"
  "$SRC/MatrixSaverView.swift"
  "$SRC/ConfigureSheet.swift"
)

FRAMEWORKS=(-framework ScreenSaver -framework AppKit -framework Foundation
            -framework Metal -framework QuartzCore -framework CoreGraphics
            -framework CoreText)

SLICES=()
SKIPPED=()

# Each architecture is best-effort. A toolchain can only produce a slice it has
# the matching Swift runtime support libraries for — Apple ships the Command
# Line Tools' Swift compatibility archives for the host architecture only, so an
# Apple Silicon Mac generally cannot cross-link an x86_64 slice, and vice versa.
# Rather than fail the whole build, we ship what this machine can actually make.
ARCHS="${ARCHS:-arm64 x86_64}"

for ARCH in $ARCHS; do
  TARGET="$ARCH-apple-macos$DEPLOY"
  echo "==> Compiling Swift for $ARCH"

  if ! swiftc -O -wmo -target "$TARGET" -sdk "$SDK" \
         -module-name MatrixSaver \
         -emit-object -o "$BUILD/$ARCH.o" \
         "${SWIFT_SOURCES[@]}" 2>"$BUILD/$ARCH.compile.log"; then
    echo "    compile failed for $ARCH:"
    sed 's/^/      /' "$BUILD/$ARCH.compile.log" | head -30
    SKIPPED+=("$ARCH")
    continue
  fi
  # Surface real diagnostics, but not the routine SDK linker chatter.
  grep -E "warning:|error:" "$BUILD/$ARCH.compile.log" 2>/dev/null \
    | grep -v "SwiftUICore" | sed 's/^/    /' | head -8 || true

  echo "==> Linking $ARCH"
  LINKED=0
  # Preferred: a real loadable bundle (MH_BUNDLE), the same product type Xcode
  # emits for a .saver. Swift's autolink records pull in the runtime.
  if clang -bundle -target "$TARGET" -isysroot "$SDK" \
        -o "$BUILD/$ARCH.bundle" "$BUILD/$ARCH.o" \
        -L"$SDK/usr/lib/swift" \
        -L"$TOOLCHAIN_SWIFT_LIB" \
        -Wl,-rpath,/usr/lib/swift \
        "${FRAMEWORKS[@]}" 2>"$BUILD/$ARCH.link.log"; then
    echo "    linked as MH_BUNDLE"
    LINKED=1
  elif swiftc -O -target "$TARGET" -sdk "$SDK" \
           -emit-library -o "$BUILD/$ARCH.bundle" \
           -module-name MatrixSaver \
           "${FRAMEWORKS[@]}" \
           "${SWIFT_SOURCES[@]}" 2>>"$BUILD/$ARCH.link.log"; then
    echo "    linked as MH_DYLIB (dlopen loads these fine)"
    LINKED=1
  fi

  if [[ "$LINKED" == "1" ]]; then
    SLICES+=("$BUILD/$ARCH.bundle")
  else
    if grep -q "swiftCompatibility" "$BUILD/$ARCH.link.log" 2>/dev/null; then
      echo "    skipping $ARCH — this toolchain has no $ARCH Swift compatibility"
      echo "    libraries (they are host-architecture only). Not a problem with"
      echo "    the source; build on an $ARCH Mac if you need that slice."
    else
      echo "    skipping $ARCH — link failed:"
      sed 's/^/      /' "$BUILD/$ARCH.link.log" | grep -v SwiftUICore | head -15
    fi
    SKIPPED+=("$ARCH")
  fi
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

echo "==> Assembling $NAME.saver"
mkdir -p "$SAVER/Contents/MacOS" "$SAVER/Contents/Resources"
cp "$HERE/Resources/Info.plist" "$SAVER/Contents/Info.plist"
cp "$BUILD/$EXEC"               "$SAVER/Contents/MacOS/$EXEC"
chmod +x "$SAVER/Contents/MacOS/$EXEC"

# Always ship the shader source — it's the runtime-compile fallback, and it
# costs 8 KB. Ship the precompiled library too when we managed to build one.
cp "$SRC/Shaders.metal" "$SAVER/Contents/Resources/Shaders.metal"
if [[ "$HAVE_METALLIB" == "1" ]]; then
  cp "$BUILD/default.metallib" "$SAVER/Contents/Resources/default.metallib"
fi

# macOS 14+ will refuse to load an unsigned screen saver. An ad-hoc signature
# is enough for something you built yourself on your own machine.
echo "==> Signing (ad-hoc)"
codesign --force --sign - --timestamp=none "$SAVER"
codesign --verify --verbose "$SAVER" 2>&1 | sed 's/^/    /'

echo ""
echo "Built: $SAVER"
if [[ ${#SKIPPED[@]} -gt 0 ]]; then
  echo "Note:  skipped architecture(s): ${SKIPPED[*]} — see above. The saver will"
  echo "       run natively on this Mac regardless."
fi

# ------------------------------------------------------------ install

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Library/Screen Savers"
  mkdir -p "$DEST"
  rm -rf "$DEST/$NAME.saver"
  cp -R "$SAVER" "$DEST/"
  echo "Installed to: $DEST/$NAME.saver"
  # The screen saver host caches loaded bundles; restart it so the new build
  # is picked up without logging out.
  killall legacyScreenSaver 2>/dev/null || true
  killall ScreenSaverEngine 2>/dev/null || true
  echo ""
  echo "Open System Settings > Screen Saver and pick \"3D Matrix Code\"."
fi
