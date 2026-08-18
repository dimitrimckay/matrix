//
//  ConfigureSheet.swift
//  3D Matrix Code
//
//  The Options sheet, built in code (no nib) so the bundle stays small and
//  there's no legacy NIB format to break on a future macOS.
//  Option names mirror the 2008 original.
//

import AppKit
import ScreenSaver

final class ConfigureSheetController: NSObject {

    var onClose: (() -> Void)?
    private(set) var window: NSWindow!

    private var settings = Settings.load()

    private var controls: [String: NSControl] = [:]
    private var valueLabels: [String: NSTextField] = [:]

    private struct SliderSpec {
        let key: String
        let title: String
        let min: Double
        let max: Double
        let get: (Settings) -> Double
        let set: (inout Settings, Double) -> Void
        let format: (Double) -> String
    }

    private let sliders: [SliderSpec] = [
        SliderSpec(key: "glyphSize", title: "Glyph Size", min: 0.5, max: 2.6,
                   get: { $0.glyphSize }, set: { $0.glyphSize = $1 },
                   format: { String(format: "%.2f", $0) }),
        SliderSpec(key: "density", title: "Line Density", min: 120, max: 3600,
                   get: { $0.density }, set: { $0.density = $1 },
                   format: { String(format: "%.0f", $0) }),
        SliderSpec(key: "trail", title: "Trail Length", min: 8, max: 48,
                   get: { $0.trail }, set: { $0.trail = $1 },
                   format: { String(format: "%.0f", $0) }),
        SliderSpec(key: "fallSpeed", title: "Fall Speed", min: 0, max: 60,
                   get: { $0.fallSpeed }, set: { $0.fallSpeed = $1 },
                   format: { String(format: "%.1f", $0) }),
        SliderSpec(key: "cycleRate", title: "Glyph Cycle Rate", min: 0, max: 14,
                   get: { $0.cycleRate }, set: { $0.cycleRate = $1 },
                   format: { String(format: "%.2f", $0) }),
        SliderSpec(key: "rotAmount", title: "Rotation Amount", min: 0, max: 1,
                   get: { $0.rotAmount }, set: { $0.rotAmount = $1 },
                   format: { String(format: "%.2f", $0) }),
        SliderSpec(key: "fwdSpeed", title: "Forward / Back Speed", min: -40, max: 40,
                   get: { $0.fwdSpeed }, set: { $0.fwdSpeed = $1 },
                   format: { String(format: "%.1f", $0) }),
        SliderSpec(key: "fov", title: "Field of View", min: 35, max: 100,
                   get: { $0.fov }, set: { $0.fov = $1 },
                   format: { String(format: "%.0f°", $0) }),
        SliderSpec(key: "bulletFreq", title: "Bullet Time Interval", min: 20, max: 240,
                   get: { $0.bulletFreq }, set: { $0.bulletFreq = $1 },
                   format: { String(format: "%.0fs", $0) }),
        SliderSpec(key: "fogDist", title: "Fog Distance", min: 30, max: 240,
                   get: { $0.fogDist }, set: { $0.fogDist = $1 },
                   format: { String(format: "%.0f", $0) }),
        SliderSpec(key: "bloom", title: "Bloom", min: 0, max: 1.6,
                   get: { $0.bloom }, set: { $0.bloom = $1 },
                   format: { String(format: "%.2f", $0) }),
        SliderSpec(key: "exposure", title: "Brightness", min: 0.3, max: 2.5,
                   get: { $0.exposure }, set: { $0.exposure = $1 },
                   format: { String(format: "%.2f", $0) })
    ]

    private struct CheckSpec {
        let key: String
        let title: String
        let get: (Settings) -> Bool
        let set: (inout Settings, Bool) -> Void
    }

    private let checks: [CheckSpec] = [
        CheckSpec(key: "rotations", title: "3D Code Rotations",
                  get: { $0.rotations }, set: { $0.rotations = $1 }),
        CheckSpec(key: "sway", title: "Sideways Movement",
                  get: { $0.sway }, set: { $0.sway = $1 }),
        CheckSpec(key: "moveFwd", title: "Move Forward / Back",
                  get: { $0.moveFwd }, set: { $0.moveFwd = $1 }),
        CheckSpec(key: "randomFwd", title: "Random Forward / Back Movement",
                  get: { $0.randomFwd }, set: { $0.randomFwd = $1 }),
        CheckSpec(key: "bulletTime", title: "Bullet Time",
                  get: { $0.bulletTime }, set: { $0.bulletTime = $1 }),
        CheckSpec(key: "mainMonitorOnly", title: "Display On Primary Monitor Only",
                  get: { $0.mainMonitorOnly }, set: { $0.mainMonitorOnly = $1 })
    ]

    private struct ColorSpec {
        let key: String
        let title: String
        let get: (Settings) -> NSColor
        let set: (inout Settings, NSColor) -> Void
    }

    private let colors: [ColorSpec] = [
        ColorSpec(key: "codeColor", title: "Main Code Colour",
                  get: { $0.codeColor }, set: { $0.codeColor = $1 }),
        ColorSpec(key: "headColor", title: "Highlight Colour",
                  get: { $0.headColor }, set: { $0.headColor = $1 }),
        ColorSpec(key: "bgColor", title: "Background Colour",
                  get: { $0.bgColor }, set: { $0.bgColor = $1 })
    ]

    override init() {
        super.init()
        buildWindow()
        syncFromSettings()
    }

    // MARK: - Layout

    private func buildWindow() {
        let width: CGFloat = 460
        let pad: CGFloat = 20
        let rowH: CGFloat = 24
        let gap: CGFloat = 10

        let contentHeight = pad
            + CGFloat(sliders.count) * (rowH + gap)
            + CGFloat(checks.count)  * (rowH + 4)
            + CGFloat(colors.count)  * (rowH + 6)
            + 60 + pad

        let content = NSView(frame: NSRect(x: 0, y: 0, width: width, height: contentHeight))
        var y = contentHeight - pad - rowH

        for spec in sliders {
            let label = makeLabel(spec.title, x: pad, y: y, w: 190, align: .left)
            let value = makeLabel("", x: width - pad - 60, y: y, w: 60, align: .right)
            value.textColor = .secondaryLabelColor
            let slider = NSSlider(frame: NSRect(x: pad + 196, y: y,
                                                width: width - pad * 2 - 196 - 66, height: rowH))
            slider.minValue = spec.min
            slider.maxValue = spec.max
            slider.target = self
            slider.action = #selector(sliderChanged(_:))
            slider.identifier = NSUserInterfaceItemIdentifier(spec.key)
            content.addSubview(label); content.addSubview(value); content.addSubview(slider)
            controls[spec.key] = slider
            valueLabels[spec.key] = value
            y -= (rowH + gap)
        }

        for spec in checks {
            let box = NSButton(checkboxWithTitle: spec.title, target: self,
                               action: #selector(checkChanged(_:)))
            box.frame = NSRect(x: pad, y: y, width: width - pad * 2, height: rowH)
            box.identifier = NSUserInterfaceItemIdentifier(spec.key)
            content.addSubview(box)
            controls[spec.key] = box
            y -= (rowH + 4)
        }

        for spec in colors {
            let label = makeLabel(spec.title, x: pad, y: y, w: 220, align: .left)
            let well = NSColorWell(frame: NSRect(x: pad + 226, y: y, width: 64, height: rowH))
            well.target = self
            well.action = #selector(colorChanged(_:))
            well.identifier = NSUserInterfaceItemIdentifier(spec.key)
            content.addSubview(label); content.addSubview(well)
            controls[spec.key] = well
            y -= (rowH + 6)
        }

        // Buttons
        let okButton = NSButton(title: "OK", target: self, action: #selector(okPressed(_:)))
        okButton.bezelStyle = .rounded
        okButton.keyEquivalent = "\r"
        okButton.frame = NSRect(x: width - pad - 90, y: pad, width: 90, height: 30)

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed(_:)))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: width - pad - 186, y: pad, width: 90, height: 30)

        let resetButton = NSButton(title: "Restore Defaults", target: self,
                                   action: #selector(resetPressed(_:)))
        resetButton.bezelStyle = .rounded
        resetButton.frame = NSRect(x: pad, y: pad, width: 150, height: 30)

        content.addSubview(okButton)
        content.addSubview(cancelButton)
        content.addSubview(resetButton)

        let w = NSWindow(contentRect: content.frame,
                         styleMask: [.titled],
                         backing: .buffered,
                         defer: false)
        w.title = "3D Matrix Code"
        w.contentView = content
        window = w
    }

    private func makeLabel(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat,
                           align: NSTextAlignment) -> NSTextField {
        let f = NSTextField(labelWithString: text)
        f.frame = NSRect(x: x, y: y + 3, width: w, height: 18)
        f.alignment = align
        f.font = NSFont.systemFont(ofSize: 12)
        return f
    }

    // MARK: - Sync

    private func syncFromSettings() {
        for spec in sliders {
            (controls[spec.key] as? NSSlider)?.doubleValue = spec.get(settings)
            valueLabels[spec.key]?.stringValue = spec.format(spec.get(settings))
        }
        for spec in checks {
            (controls[spec.key] as? NSButton)?.state = spec.get(settings) ? .on : .off
        }
        for spec in colors {
            (controls[spec.key] as? NSColorWell)?.color = spec.get(settings)
        }
    }

    // MARK: - Actions

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let id = sender.identifier?.rawValue,
              let spec = sliders.first(where: { $0.key == id }) else { return }
        spec.set(&settings, sender.doubleValue)
        valueLabels[id]?.stringValue = spec.format(sender.doubleValue)
    }

    @objc private func checkChanged(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let spec = checks.first(where: { $0.key == id }) else { return }
        spec.set(&settings, sender.state == .on)
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        guard let id = sender.identifier?.rawValue,
              let spec = colors.first(where: { $0.key == id }) else { return }
        spec.set(&settings, sender.color)
    }

    @objc private func resetPressed(_ sender: Any) {
        Settings.restoreDefaults()
        settings = Settings()
        syncFromSettings()
    }

    @objc private func okPressed(_ sender: Any) {
        settings.save()
        closeSheet()
    }

    @objc private func cancelPressed(_ sender: Any) {
        settings = Settings.load()
        syncFromSettings()
        closeSheet()
    }

    private func closeSheet() {
        NSColorPanel.shared.close()
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.orderOut(nil)
        }
        onClose?()
    }
}
