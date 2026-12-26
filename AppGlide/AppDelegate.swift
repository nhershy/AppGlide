//
//  AppDelegate.swift
//  AppGlide
//

import AppKit
import ApplicationServices
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appSwitcher: AppSwitcher?
    private var gestureMonitor: GestureMonitor?
    private var musicController: MusicController?
    private var musicOverlay: MusicOverlay?
    private var mouseScrollMonitor: MouseScrollMonitor?
    private var mouseTouchMonitor: MouseTouchMonitor?
    private var clickCloseMonitor: ClickCloseMonitor?
    private var trustPollTask: Task<Void, Never>?
    private var menuObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        let firstRun = !defaults.bool(forKey: PrefKey.hasShownSetup)
        if firstRun {
            defaults.set(true, forKey: PrefKey.hasShownSetup)
        }
        if !AXIsProcessTrusted() {
            // Re-signing invalidates the TCC grant, so a one-shot first-run
            // prompt is not enough: re-prompt every launch until granted. The
            // system prompt also pre-adds AppGlide to the Accessibility list;
            // the Settings Status section is the manual recovery path, and
            // only the true first run auto-opens the Settings window.
            AppLog.log("accessibility not trusted at launch; prompting")
            let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
            if firstRun {
                SettingsWindowController.shared.show()
            }
            startTrustPolling()
        }
        reconcileLoginItem()
        // Both can change behind the app's back (System Settings); re-read
        // them whenever a menu opens so the menu never shows a stale answer.
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                SetupMonitor.shared.refresh()
                LaunchAtLogin.shared.refresh()
            }
        }

        let switcher = AppSwitcher()
        let monitor = GestureMonitor(switcher: switcher)
        let music = MusicController()
        let overlay = MusicOverlay(controller: music)
        appSwitcher = switcher
        gestureMonitor = monitor
        musicController = music
        musicOverlay = overlay
        monitor.onMusicGesture = { [weak overlay] in overlay?.toggle() }
        monitor.start()

        let mouse = MouseScrollMonitor(gestureMonitor: monitor)
        mouseScrollMonitor = mouse
        mouse.start()

        let touch = MouseTouchMonitor(gestureMonitor: monitor, scrollMonitor: mouse)
        mouseTouchMonitor = touch
        touch.start()

        let clickClose = ClickCloseMonitor(switcher: switcher, gestureMonitor: monitor)
        clickCloseMonitor = clickClose
        clickClose.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Idempotent retries: recover the taps if Accessibility was granted
        // after launch.
        mouseScrollMonitor?.start()
        clickCloseMonitor?.start()
        SetupMonitor.shared.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        trustPollTask?.cancel()
        clickCloseMonitor?.stop()
        mouseTouchMonitor?.stop()
        mouseScrollMonitor?.stop()
        gestureMonitor?.stop()
    }

    /// Untrusted at launch: poll until the user grants Accessibility so the
    /// event taps and the accurate AX window filter recover without a relaunch.
    private func startTrustPolling() {
        trustPollTask?.cancel()
        trustPollTask = Task { [weak self] in
            while !Task.isCancelled, !AXIsProcessTrusted() {
                try? await Task.sleep(for: .seconds(3))
            }
            guard !Task.isCancelled, let self else { return }
            AppLog.log("accessibility granted; starting taps and rebuilding session")
            self.mouseScrollMonitor?.start()
            self.clickCloseMonitor?.start()
            self.appSwitcher?.accessibilityTrustDidChange()
            SetupMonitor.shared.refresh()
            self.trustPollTask = nil
        }
    }

    /// A login item registered from a build directory keeps pointing there.
    /// When running from /Applications with the login item enabled, re-register
    /// once so it resolves to the installed copy.
    private func reconcileLoginItem() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasPrefix("/Applications/"),
              SMAppService.mainApp.status == .enabled,
              UserDefaults.standard.string(forKey: PrefKey.loginItemPath) != bundlePath else {
            return
        }
        try? SMAppService.mainApp.unregister()
        try? SMAppService.mainApp.register()
        UserDefaults.standard.set(bundlePath, forKey: PrefKey.loginItemPath)
    }
}
