//
//  MenuBarView.swift
//  AppGlide
//

import SwiftUI

/// The menu holds only what is worth reaching without opening a window: the
/// pause switch, launch at login, and warnings that appear only while
/// something is silently getting in the way — a missing permission, or macOS
/// answering the same swipe. Set-once preferences live in Settings.
struct MenuBarView: View {
    @AppStorage(PrefKey.isPaused) private var isPaused = false
    @ObservedObject private var setup = SetupMonitor.shared

    var body: some View {
        Toggle("Pause AppGlide", isOn: $isPaused)
        LaunchAtLoginToggle("Launch at Login")
        if !setup.axTrusted {
            Button {
                NSWorkspace.shared.open(SetupStatus.accessibilitySettingsURL)
            } label: {
                Label("Accessibility Access Needed…", systemImage: "exclamationmark.triangle")
            }
        }
        if setup.gestureConflict {
            // Opens AppGlide's own Settings rather than the Trackpad pane:
            // the Status row there says which option to change.
            Button {
                SettingsWindowController.shared.show()
            } label: {
                Label("3-Finger Swipe Conflict…", systemImage: "exclamationmark.triangle")
            }
        }
        Divider()
        Button("Settings…") {
            SettingsWindowController.shared.show()
        }
        .keyboardShortcut(",")
        Button("Quit AppGlide") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}

/// Menu bar glyphs. The paused one is the same template drawn faint, the
/// system's own convention for an inactive status item.
enum MenuBarIcon {
    static let active = NSImage(named: "MenuBarIcon") ?? NSImage()

    static let paused: NSImage = {
        let base = active
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.4)
            return true
        }
        // Template rendering keeps the alpha, so the faintness survives the
        // menu bar's own tinting in light and dark.
        image.isTemplate = true
        return image
    }()
}
