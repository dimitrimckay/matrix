//
//  MatrixSaverView.swift
//  3D Matrix Code
//
//  The ScreenSaverView entry point. Named as the bundle's NSPrincipalClass.
//

import ScreenSaver
import AppKit
import Metal
import QuartzCore

@objc(MatrixSaverView)
public final class MatrixSaverView: ScreenSaverView {

    private let device: MTLDevice? = MTLCreateSystemDefaultDevice()
    private var renderer: MatrixRenderer?
    private var sheetController: ConfigureSheetController?
    private var isSecondaryAndDisabled = false

    // MARK: - Lifecycle

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        commonInit()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        animationTimeInterval = 1.0 / 60.0
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize

        guard let device = device else {
            NSLog("3D Matrix Code: no Metal device available")
            return
        }
        renderer = MatrixRenderer(device: device, isPreview: isPreview)
        if renderer == nil {
            NSLog("3D Matrix Code: renderer failed to initialise")
        }
    }

    public override func makeBackingLayer() -> CALayer {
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

    public override var isOpaque: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()

        // "Display On Primary Monitor Only" — on every other screen we simply
        // stay black rather than spending a GPU budget on it.
        if let w = window, let main = NSScreen.screens.first {
            let settings = Settings.load()
            isSecondaryAndDisabled = settings.mainMonitorOnly && w.screen !== main
        }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    public override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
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

    // MARK: - Animation

    public override func startAnimation() {
        super.startAnimation()
        renderer?.reloadSettings()
        updateDrawableSize()
    }

    public override func stopAnimation() {
        super.stopAnimation()
    }

    public override func animateOneFrame() {
        super.animateOneFrame()
        guard !isSecondaryAndDisabled,
              let l = metalLayer,
              let renderer = renderer,
              l.drawableSize.width > 0, l.drawableSize.height > 0,
              let drawable = l.nextDrawable()
        else { return }
        renderer.draw(in: drawable, drawableSize: l.drawableSize)
    }

    // ScreenSaverView draws through the layer; nothing to do here, but the
    // base class expects the override to exist for the preview path.
    public override func draw(_ rect: NSRect) {
        // Intentionally empty — CAMetalLayer owns the pixels.
    }

    // MARK: - Configure sheet

    public override var hasConfigureSheet: Bool { true }

    public override var configureSheet: NSWindow? {
        if sheetController == nil {
            sheetController = ConfigureSheetController()
        }
        sheetController?.onClose = { [weak self] in
            self?.renderer?.reloadSettings()
        }
        return sheetController?.window
    }
}
