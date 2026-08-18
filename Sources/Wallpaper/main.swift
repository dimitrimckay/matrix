//
//  main.swift
//  3D Matrix Wallpaper
//
//  Bare NSApplication bootstrap — no storyboard/nib, matching the rest of
//  this project's no-Xcode-project approach.
//

import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
