//
//  AppDelegate.swift
//  3D Matrix Wallpaper
//
//  Menu-bar-only app (no Dock icon, no windows that can become key): one
//  WallpaperWindow per connected screen, rebuilt whenever the display
//  configuration changes, paused during sleep so it doesn't burn a GPU
//  budget on a screen nobody can see.
//

import AppKit
import Metal
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private let device = MTLCreateSystemDefaultDevice()
    private var windows: [WallpaperWindow] = []
    private var statusItem: NSStatusItem!
    private var sheetController: ConfigureSheetController?
    private var running = true
    private var qualityItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildStatusItem()
        rebuildWindows()

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake),
            name: NSWorkspace.didWakeNotification, object: nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        windows.forEach { $0.matrixView.stop() }
    }

    // MARK: - Status item

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "square.stack.3d.forward.dottedline",
            accessibilityDescription: "3D Matrix Wallpaper")
        statusItem.button?.toolTip = "3D Matrix Wallpaper"

        let menu = NSMenu()
        menu.delegate = self

        qualityItem = NSMenuItem(title: "Quality: —", action: nil, keyEquivalent: "")
        qualityItem.isEnabled = false
        menu.addItem(qualityItem)
        menu.addItem(.separator())

        let options = NSMenuItem(title: "Options…", action: #selector(openOptions), keyEquivalent: ",")
        menu.addItem(options)

        let pause = NSMenuItem(title: "Pause", action: #selector(togglePause), keyEquivalent: "p")
        menu.addItem(pause)

        menu.addItem(.separator())

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.state = launchAtLoginEnabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit 3D Matrix Wallpaper", action: #selector(quit), keyEquivalent: "q")

        for item in menu.items { item.target = self }
        statusItem.menu = menu
    }

    // MARK: - NSMenuDelegate

    /// Refreshed on open rather than on a running timer — nobody's looking
    /// at it while the menu is closed, so there's no reason to poll for it.
    func menuWillOpen(_ menu: NSMenu) {
        let scales = windows.compactMap { $0.matrixView.renderer?.qualityScale }
        guard !scales.isEmpty else {
            qualityItem.title = "Quality: —"
            return
        }
        // The worst-off display is the one actually constraining the field
        // right now, so that's the number worth surfacing.
        let worst = scales.min() ?? 1.0
        let pct = Int((worst * 100).rounded())
        qualityItem.title = scales.count > 1 ? "Quality: \(pct)% (min)" : "Quality: \(pct)%"
    }

    // MARK: - Windows

    private func rebuildWindows() {
        windows.forEach { $0.matrixView.stop(); $0.orderOut(nil) }
        windows = NSScreen.screens.map { WallpaperWindow(screen: $0, device: device) }
        windows.forEach { $0.orderFront(nil) }
        if running { windows.forEach { $0.matrixView.start() } }
    }

    @objc private func screensChanged() {
        rebuildWindows()
    }

    @objc private func willSleep() {
        windows.forEach { $0.matrixView.stop() }
    }

    @objc private func didWake() {
        guard running else { return }
        windows.forEach { $0.matrixView.start() }
    }

    // MARK: - Menu actions

    @objc private func openOptions() {
        if sheetController == nil {
            sheetController = ConfigureSheetController()
        }
        sheetController?.onClose = { [weak self] in
            self?.windows.forEach { $0.matrixView.reloadSettings() }
        }
        sheetController?.window.center()
        sheetController?.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePause(_ sender: NSMenuItem) {
        running.toggle()
        sender.title = running ? "Pause" : "Resume"
        if running {
            windows.forEach { $0.matrixView.start() }
        } else {
            windows.forEach { $0.matrixView.stop() }
        }
    }

    // MARK: - Launch at Login

    private var launchAtLoginEnabled: Bool {
        if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }
        return false
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        guard #available(macOS 13.0, *) else {
            let alert = NSAlert()
            alert.messageText = "Requires macOS 13 or later"
            alert.informativeText = "Launch at Login needs SMAppService, added in macOS Ventura. "
                + "On this version of macOS, add the app in System Settings > General > Login Items instead."
            alert.runModal()
            return
        }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
        } catch {
            NSLog("3D Matrix Wallpaper: launch-at-login toggle failed — %@", error.localizedDescription)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
