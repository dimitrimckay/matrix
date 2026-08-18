//
//  Settings.swift
//  3D Matrix Code
//
//  Option names deliberately echo the original screensaver's Options sheet.
//

import Foundation
import ScreenSaver
import AppKit

let kModuleBundleIdentifier = "com.uselesscreations.3DMatrixCode"

struct Settings {

    var glyphSize:  Double = 1.00
    var density:    Double = 1900      // "Line Density"
    var trail:      Double = 28        // glyphs per falling line
    var fallSpeed:  Double = 20
    var cycleRate:  Double = 5.5

    var rotations:  Bool   = true      // "3D Code Rotations"
    var rotAmount:  Double = 0.18
    var sway:       Bool   = true      // "Sideways Movement"
    var moveFwd:    Bool   = true      // "Move Forward/Back"
    var randomFwd:  Bool   = true      // "Random Forward/Back Movement"
    var fwdSpeed:   Double = 13        // "Forward/Back Speed"
    var fov:        Double = 62

    var bulletTime: Bool   = true      // periodic near-freeze with a camera orbit
    var bulletFreq: Double = 75        // average seconds between events

    var codeColor:  NSColor = NSColor(srgbRed: 0.133, green: 1.000, blue: 0.369, alpha: 1)
    var headColor:  NSColor = NSColor(srgbRed: 0.847, green: 1.000, blue: 0.894, alpha: 1)
    var bgColor:    NSColor = NSColor.black

    var fogDist:    Double = 130
    var bloom:      Double = 0.72
    var exposure:   Double = 1.20

    var mainMonitorOnly: Bool = false  // "Display On Primary Monitor Only"

    // ------------------------------------------------------------ storage

    private static let keys = [
        "GlyphSize", "LineDensity", "Trail", "FallSpeed", "CycleRate",
        "CodeRotation", "RotAmount", "MoveSideways", "MoveForward",
        "RandomForward", "ForwardSpeed", "FOV", "FogDistance", "Bloom",
        "Exposure", "MainMonitorOnly", "BulletTime", "BulletFreq"
    ]

    static func defaultsStore() -> UserDefaults {
        // Swift imports +defaultsForModuleWithName: as init?(forModuleWithName:).
        // The bundle identifier is still the right value to hand it — that's
        // what names the per-module preferences domain.
        return ScreenSaverDefaults(forModuleWithName: kModuleBundleIdentifier)
            ?? UserDefaults.standard
    }

    static func load() -> Settings {
        var s = Settings()
        let d = defaultsStore()

        // Nothing stored yet — hand back the factory defaults.
        guard d.object(forKey: "GlyphSize") != nil else { return s }

        s.glyphSize = d.double(forKey: "GlyphSize")
        s.density   = d.double(forKey: "LineDensity")
        s.trail     = d.double(forKey: "Trail")
        s.fallSpeed = d.double(forKey: "FallSpeed")
        s.cycleRate = d.double(forKey: "CycleRate")
        s.rotations = d.bool(forKey: "CodeRotation")
        s.rotAmount = d.double(forKey: "RotAmount")
        s.sway      = d.bool(forKey: "MoveSideways")
        s.moveFwd   = d.bool(forKey: "MoveForward")
        s.randomFwd = d.bool(forKey: "RandomForward")
        s.fwdSpeed  = d.double(forKey: "ForwardSpeed")
        s.fov       = d.double(forKey: "FOV")
        s.fogDist   = d.double(forKey: "FogDistance")
        s.bloom     = d.double(forKey: "Bloom")
        s.exposure  = d.double(forKey: "Exposure")
        s.mainMonitorOnly = d.bool(forKey: "MainMonitorOnly")

        // Added after the first release: a store written by an earlier build has
        // no entry for these, and `bool(forKey:)` would silently report false.
        // Fall back to the factory value rather than quietly disabling them.
        s.bulletTime = d.object(forKey: "BulletTime") != nil
            ? d.bool(forKey: "BulletTime") : true
        s.bulletFreq = d.object(forKey: "BulletFreq") != nil
            ? d.double(forKey: "BulletFreq") : 75

        s.codeColor = Settings.color(d, "CodeColour") ?? s.codeColor
        s.headColor = Settings.color(d, "HighlightColour") ?? s.headColor
        s.bgColor   = Settings.color(d, "BGColour") ?? s.bgColor

        // Guard against a partially-written or corrupt store.
        if s.density < 50 { s.density = 1900 }
        if s.trail   < 4  { s.trail = 28 }
        if s.fov     < 20 { s.fov = 62 }
        if s.glyphSize <= 0 { s.glyphSize = 1.0 }
        if s.bulletFreq < 10 { s.bulletFreq = 75 }

        return s
    }

    func save() {
        let d = Settings.defaultsStore()
        d.set(glyphSize, forKey: "GlyphSize")
        d.set(density,   forKey: "LineDensity")
        d.set(trail,     forKey: "Trail")
        d.set(fallSpeed, forKey: "FallSpeed")
        d.set(cycleRate, forKey: "CycleRate")
        d.set(rotations, forKey: "CodeRotation")
        d.set(rotAmount, forKey: "RotAmount")
        d.set(sway,      forKey: "MoveSideways")
        d.set(moveFwd,   forKey: "MoveForward")
        d.set(randomFwd, forKey: "RandomForward")
        d.set(fwdSpeed,  forKey: "ForwardSpeed")
        d.set(fov,       forKey: "FOV")
        d.set(fogDist,   forKey: "FogDistance")
        d.set(bloom,     forKey: "Bloom")
        d.set(exposure,  forKey: "Exposure")
        d.set(mainMonitorOnly, forKey: "MainMonitorOnly")
        d.set(bulletTime, forKey: "BulletTime")
        d.set(bulletFreq, forKey: "BulletFreq")
        Settings.setColor(d, "CodeColour", codeColor)
        Settings.setColor(d, "HighlightColour", headColor)
        Settings.setColor(d, "BGColour", bgColor)
        d.synchronize()
    }

    static func restoreDefaults() {
        let d = defaultsStore()
        for k in keys { d.removeObject(forKey: k) }
        for k in ["CodeColour", "HighlightColour", "BGColour"] { d.removeObject(forKey: k) }
        d.synchronize()
    }

    // Colours are stored as three sRGB components rather than archived
    // NSColor data, which keeps the plist readable and version-proof.
    private static func color(_ d: UserDefaults, _ key: String) -> NSColor? {
        guard let a = d.array(forKey: key) as? [Double], a.count >= 3 else { return nil }
        return NSColor(srgbRed: CGFloat(a[0]), green: CGFloat(a[1]), blue: CGFloat(a[2]), alpha: 1)
    }

    private static func setColor(_ d: UserDefaults, _ key: String, _ c: NSColor) {
        let s = c.usingColorSpace(.sRGB) ?? c
        d.set([Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent)],
              forKey: key)
    }
}

extension NSColor {
    /// Linear-ish RGB triple for the shader. The original tone-mapped in sRGB
    /// space, so the colour values are passed straight through.
    var rgbTriple: (Float, Float, Float) {
        let s = usingColorSpace(.sRGB) ?? NSColor.green
        return (Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent))
    }
}
