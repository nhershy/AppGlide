//
//  LaunchAtLogin.swift
//  AppGlide
//

import Combine
import ServiceManagement
import SwiftUI

/// The login-item switch, shared by the menu and the Settings window. One
/// model backs every toggle, so flipping it in one place updates the other,
/// and the published value is always read back from the system rather than
/// assumed — a refused registration snaps the toggle back.
@MainActor
final class LaunchAtLogin: ObservableObject {
    static let shared = LaunchAtLogin()

    @Published private(set) var isEnabled = SMAppService.mainApp.status == .enabled

    private init() {
        AppLog.log("launch at login: \(isEnabled ? "on" : "off") at launch (status \(SMAppService.mainApp.status.rawValue))")
    }

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            AppLog.log("launch at login \(enabled ? "register" : "unregister") failed: \(error.localizedDescription)")
        }
        refresh()
    }

    /// The user can also change this in System Settings → Login Items.
    func refresh() {
        let status = SMAppService.mainApp.status
        let enabled = status == .enabled
        if enabled != isEnabled {
            // Raw status: 0 notRegistered, 1 enabled, 2 requiresApproval, 3 notFound.
            AppLog.log("launch at login: now \(enabled ? "on" : "off") (status \(status.rawValue))")
            isEnabled = enabled
        }
    }
}

struct LaunchAtLoginToggle: View {
    let title: String
    @ObservedObject private var model = LaunchAtLogin.shared

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { model.isEnabled },
            set: { model.set($0) }
        ))
    }
}
