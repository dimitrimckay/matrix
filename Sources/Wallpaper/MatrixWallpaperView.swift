//
//  MatrixWallpaperView.swift
//  3D Matrix Wallpaper
//
//  Plain NSView equivalent of MatrixSaverView, for hosting the same
//  MatrixRenderer full-time on the desktop instead of behind the lock
//  screen. Driven by its own Timer rather than ScreenSaverView's
//  animateOneFrame, since there's no ScreenSaverView here.
//

import AppKit
import Metal
import QuartzCore

final class MatrixWallpaperView: NSView {

    private let device: MTLDevice?
    private(set) var renderer: MatrixRenderer?
    private var displayTimer: Timer?

    init(frame: NSRect, device: MTLDevice?) {
        self.device = device
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize

        if let device = device {
            renderer = MatrixRenderer(device: device, isPreview: false)
            if renderer == nil {
                NSLog("3D Matrix Wallpaper: renderer failed to initialise")
            }
        } else {
            NSLog("3D Matrix Wallpaper: no Metal device available")
        }
    }

    required init?(coder: NSCoder) {
        fatalError("MatrixWallpaperView is created programmatically")
    }

    override func makeBackingLayer() -> CALayer {
        let l = CAMetalLayer()
        l.device = device
        l.pixelFormat = .bgra8Unorm
        l.framebufferOnly = true
        l.isOpaque = true
        l.backgroundColor = NSColor.black.cgColor
        l.needsDisplayOnBoundsChange = true
        l.presentsWithTransaction = false
        return l
    }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        guard let l = metalLayer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        l.contentsScale = scale
        let size = CGSize(width: max(bounds.width * scale, 1),
                          height: max(bounds.height * scale, 1))
        if l.drawableSize != size { l.drawableSize = size }
    }

    func reloadSettings() {
        renderer?.reloadSettings()
    }

    // MARK: - Run loop

    func start() {
        guard displayTimer == nil else { return }
        updateDrawableSize()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        displayTimer = t
    }

    func stop() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    private func tick() {
        guard window?.isVisible == true,
              let l = metalLayer, let renderer = renderer,
              l.drawableSize.width > 0, l.drawableSize.height > 0,
              let drawable = l.nextDrawable()
        else { return }
        renderer.draw(in: drawable, drawableSize: l.drawableSize)
    }
}
