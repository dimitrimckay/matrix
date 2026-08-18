//
//  WallpaperWindow.swift
//  3D Matrix Wallpaper
//
//  One borderless, click-through window per screen, sitting one level above
//  the Finder desktop picture and below desktop icons — the standard trick
//  for a "live wallpaper": icons and Stage Manager stay usable, nothing
//  about the window ever takes focus or shows up in the window switcher.
//

import AppKit
import CoreGraphics
import Metal

final class WallpaperWindow: NSWindow {

    let matrixView: MatrixWallpaperView

    init(screen: NSScreen, device: MTLDevice?) {
        matrixView = MatrixWallpaperView(frame: screen.frame, device: device)

        // NSWindow's actual designated initializer omits `screen:` — that
        // overload is a convenience initializer, and calling it from a
        // subclass without also overriding the designated one traps at
        // runtime ("unimplemented initializer"). Position onto the target
        // screen afterward with setFrame(_:display:) instead.
        super.init(contentRect: screen.frame, styleMask: [.borderless],
                   backing: .buffered, defer: false)

        isOpaque = true
        hasShadow = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        backgroundColor = .black
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]

        // One CGWindowLevelKey step above the desktop picture, below icons.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)

        contentView = matrixView
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
