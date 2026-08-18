# 3D Matrix Code — rebuilt for Apple Silicon

[![Build](https://github.com/dimitrimckay/matrix/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/dimitrimckay/matrix/actions/workflows/build.yml?query=branch%3Amain)

A ground-up Swift + Metal rebuild of **3D Matrix Code v1.1.1** by Robert Bennett
(Useless Creations, 2008), so it runs on current Macs and current macOS.

---

## Why the original stopped working

Unpacking `3DMatrixCodeSS.Registered.dmg` shows exactly what broke, and it's three
separate things stacked on top of each other:

| | Original | Now |
|---|---|---|
| **Architectures** | `ppc_7400`, `i386`, `x86_64` | No `arm64` slice at all — nothing to run on Apple Silicon |
| **Graphics** | OpenGL fixed-function (`glMatrixMode`, `glShadeModel`, `glColor4f`) | OpenGL deprecated since macOS 10.14; fixed-function is long gone |
| **Host process** | Ran directly in `ScreenSaverEngine` | macOS 14+ runs `.saver` plugins sandboxed inside `legacyScreenSaver.appex`, and refuses unsigned bundles |

The UI layer was equally stuck: settings lived in a `Matrix3DSS.nib` in the old
NeXT-era `objects.nib` format, and the glyphs were baked into a proprietary
`useless.creations` texture container at 2008 resolutions.

## What this rebuild does differently

- **Universal binary** — `arm64` + `x86_64`, deployment target macOS 11.
- **Metal instead of OpenGL.** One instanced draw call renders the entire field;
  per-glyph placement, brightness and character selection are all computed on the
  GPU from a small per-stream buffer.
- **Glyphs rendered from a system font**, not a baked bitmap, so they stay sharp
  at any Retina resolution. Same character set as the original: half-width
  katakana (mirrored, as in the films), digits, and punctuation.
- **Additive blending**, which means no depth sorting is needed for thousands of
  overlapping transparent quads — the thing that made the 2008 version's frame
  rate wobble.
- **Frustum-shaped stream seeding.** Streams are distributed to fill exactly what
  the camera can see at every depth, so density stays even from front to back
  instead of wasting most of the field off-screen.
- **Modern polish the fixed-function pipeline couldn't do:** an HDR
  (`rgba16Float`) scene buffer, a separable-gaussian bloom pass on the leading
  glyphs, smooth depth fog, and a filmic rolloff.
- **Configuration sheet built in code**, no nib to rot.
- **Self-tuning render quality.** Frame time is tracked with a slow moving
  average; if it runs long for a sustained stretch (thermal throttling, an
  older Mac driving a 5K/6K panel, several displays at once) stream density
  eases down and bloom's two-pass blur is the first thing dropped, then both
  ease back up as headroom returns. It never exceeds the density you asked
  for in Options — this only ever gives up part of it under pressure.

The camera behaviour follows the original's options: 3D code rotations (tumbling
back through level rather than just leaning, the way the *Reloaded* trailer does),
sideways drift, and forward/back travel with the random-speed mode.

---

## Building

You need the **Xcode Command Line Tools**. Full Xcode is *not* required.

```sh
xcode-select --install     # only if you don't already have them
```

> **On the Metal compiler.** Xcode's offline `metal` compiler is *not* part of
> the Command Line Tools — `xcrun: error: unable to find utility "metal"` just
> means you have CLT and not full Xcode. That's fine. The build detects it, and
> when it's absent it ships `Shaders.metal` inside the bundle and compiles it at
> launch instead, using the Metal shader compiler built into macOS. Costs a few
> hundred milliseconds once, at screen-saver start. If you do have Xcode, the
> build precompiles a `default.metallib` and uses that instead.

Then:

```sh
./build.sh install
```

That compiles the Metal shaders, builds both architectures, `lipo`s them into a
universal binary, assembles `3D Matrix Code.saver`, ad-hoc signs it, and copies it
to `~/Library/Screen Savers/`.

Leave off `install` to just build into `./build/`.

Open **System Settings → Screen Saver** and pick **3D Matrix Code**.

### Notes

- **Ad-hoc signing is deliberate.** macOS 14+ won't load an unsigned screen saver.
  A self-signed (`codesign -s -`) bundle is fine for something you built yourself
  on your own machine. If you want to move it to another Mac, sign it with a
  Developer ID and notarize it, or that Mac will refuse it.
- **If the saver doesn't appear or doesn't update**, macOS caches loaded saver
  bundles. `build.sh install` already runs `killall legacyScreenSaver`; if it's
  still stale, log out and back in.
- **The linking step has a fallback.** The script first links a proper `MH_BUNDLE`
  (what Xcode produces for a `.saver`). If your toolchain layout makes that fail,
  it falls back to `swiftc -emit-library`; `dlopen` loads either. The script
  prints which one it used.

---

## Live wallpaper

The same renderer, settings, and Options sheet also ship as a standalone
menu-bar app that runs the field continuously on the desktop — behind icons,
in front of the desktop picture — instead of only behind the lock screen.

```sh
./build_wallpaper.sh install
```

Builds `3D Matrix Wallpaper.app`, installs it to `/Applications`, and
launches it. It's a background/accessory app (no Dock icon); click its menu
bar icon for:

- **Options…** — the same configure sheet as the screen saver
- **Pause / Resume**
- **Launch at Login** (macOS 13+, via `SMAppService`)
- **Quit**

One window is created per connected display, and the set is rebuilt
automatically when displays are connected, disconnected, or rearranged.
Rendering pauses during system sleep and resumes on wake. Because it shares
`Settings.swift`'s `ScreenSaverDefaults` store with the screen saver, the two
stay in sync — changing Options in either one changes both.

---

## Settings

Reached through the **Options…** button next to the screen saver in System Settings.
Names follow the 2008 original where the option still exists.

| Setting | Notes |
|---|---|
| Glyph Size | Size of the characters |
| Line Density | How many falling lines are in the field |
| Trail Length | Glyphs per line |
| Fall Speed | |
| Glyph Cycle Rate | How fast characters change in place |
| 3D Code Rotations | Tumbling of the whole field |
| Rotation Amount | How far it tilts |
| Sideways Movement | Lateral drift as the code falls |
| Move Forward / Back | Camera travel through the code |
| Random Forward / Back Movement | Randomises travel direction and speed |
| Forward / Back Speed | Negative travels backwards. Ignored when Random is on |
| Field of View | |
| Main Code / Highlight / Background Colour | |
| Fog Distance | How far back the code fades out |
| Bloom | Glow on the bright leading glyphs |
| Brightness | Overall exposure |
| Display On Primary Monitor Only | Other displays stay black |

Settings are stored per-module via `ScreenSaverDefaults` under
`com.uselesscreations.3DMatrixCode`. **Restore Defaults** clears them.

---

## Layout

```
Sources/
  Shaders.metal            instanced billboards, bright/blur/composite post chain
  MatrixRenderer.swift     simulation + all Metal setup/draw + quality scaling
  GlyphAtlas.swift         builds the glyph texture from a system font
  MatrixSaverView.swift    ScreenSaverView subclass (NSPrincipalClass)
  ConfigureSheet.swift     Options sheet, built programmatically — shared
  Settings.swift           ScreenSaverDefaults-backed settings — shared
  Wallpaper/
    MatrixWallpaperView.swift   plain NSView host for MatrixRenderer
    WallpaperWindow.swift       one borderless desktop-level window per screen
    AppDelegate.swift           menu bar item, window lifecycle, sleep/wake
    main.swift                  NSApplication bootstrap
Resources/
  Info.plist                screen saver bundle
  Wallpaper-Info.plist      live wallpaper app bundle
build.sh                  → 3D Matrix Code.saver
build_wallpaper.sh        → 3D Matrix Wallpaper.app
```

`MatrixRenderer`, `Settings`, and `ConfigureSheet` are shared unmodified
between the two targets; only the host (a `ScreenSaverView` vs. a plain
`NSWindow`/`NSView`) differs.

## Credit

Original concept, design and 2008 implementation: **Robert Bennett**, Useless
Creations. This is a re-implementation for current hardware, not a port of his
code — the original binary is PowerPC/Intel-only and its source was never public.

## License

MIT — see [LICENSE](LICENSE). Applies to this rebuild's code; it does not
grant any rights to the original 2008 concept or artwork beyond what's
already credited above.
