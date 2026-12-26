//
//  SetupStatus.swift
//  AppGlide
//

import ApplicationServices
import Combine
import Foundation

/// The setup prerequisites AppGlide surfaces in Settings.
struct SetupStatus {
    /// Accessibility permission — needed for accurate window detection.
    var axTrusted: Bool
    /// macOS is switching desktops with the same three-finger swipe, and
    /// there is somewhere for it to switch to. See TrackpadConflict.
    var gestureConflict: Bool

    static func check() -> SetupStatus {
        SetupStatus(
            axTrusted: AXIsProcessTrusted(),
            gestureConflict: TrackpadConflict.current()
        )
    }

    static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
    static let trackpadSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!
}

/// macOS binds the three-finger sideways swipe to "swipe between full-screen
/// applications" by default. AppGlide reads touches but cannot block that
/// gesture, so with it on, one swipe switches the desktop and the app.
///
/// The warning is deliberately narrow: with a single desktop and nothing in
/// full screen the macOS gesture has nowhere to go and the two never meet, so
/// it only counts as a conflict while a display holds more than one space.
enum TrackpadConflict {
    /// System Settings writes the gesture to both trackpad drivers.
    private static let domains = [
        "com.apple.AppleMultitouchTrackpad",
        "com.apple.driver.AppleBluetoothMultitouch.trackpad",
    ]
    private static let horizontalSwipeKey = "TrackpadThreeFingerHorizSwipeGesture"
    /// 0 = off, 1 = swipe between pages, 2 = swipe between full-screen
    /// applications (desktops).
    private static let desktopSwipe = 2

    private static var loggedUnknownSpaces = false

    static func current() -> Bool {
        let spaces = spaceCounts()
        if spaces == nil, !loggedUnknownSpaces {
            loggedUnknownSpaces = true
            AppLog.log("trackpad: could not count desktops; the 3-finger conflict warning stays off")
        }
        return isConflict(threeFingerHoriz: systemThreeFingerHoriz(), spaceCounts: spaces)
    }

    /// `threeFingerHoriz`: the stored gesture value per trackpad driver, nil
    /// where the key was never written. `spaceCounts`: spaces per display,
    /// nil when unknown — in which case there is no warning, since a warning
    /// that cannot tell whether it matters is the nag this rule exists to avoid.
    static func isConflict(threeFingerHoriz: [Int?], spaceCounts: [Int]?) -> Bool {
        let stored = threeFingerHoriz.compactMap { $0 }
        // Nothing stored anywhere is the macOS default, which is bound. A
        // driver with no entry next to one that has an entry defers to it:
        // a Mac that never had a Magic Trackpad may hold only one of the two.
        let bound = stored.isEmpty || stored.contains(desktopSwipe)
        guard bound, let spaceCounts else { return false }
        return spaceCounts.contains { $0 >= 2 }
    }

    static func systemThreeFingerHoriz() -> [Int?] {
        domains.map { domain in
            // Another app's domain is cached per process; without the
            // synchronize a change made in System Settings is never seen.
            CFPreferencesAppSynchronize(domain as CFString)
            return CFPreferencesCopyAppValue(horizontalSwipeKey as CFString, domain as CFString) as? Int
        }
    }

    /// Spaces (desktops and full-screen apps) on each display, straight from
    /// the window server. The calls are private, so they are looked up by
    /// name like MouseTouchMonitor's; nil if either is gone or the answer is
    /// not in the expected shape.
    static func spaceCounts() -> [Int]? {
        typealias MainConnection = @convention(c) () -> Int32
        typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?
        guard let handle = dlopen(nil, RTLD_NOW),
              let mainConnection = dlsym(handle, "CGSMainConnectionID"),
              let copySpaces = dlsym(handle, "CGSCopyManagedDisplaySpaces") else {
            return nil
        }
        let connection = unsafeBitCast(mainConnection, to: MainConnection.self)()
        guard let displays = unsafeBitCast(copySpaces, to: CopyManagedDisplaySpaces.self)(connection)?
            .takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else {
            return nil
        }
        return displays.map { ($0["Spaces"] as? [Any])?.count ?? 0 }
    }
}

/// Live setup state for views that must react to it — the menu shows a
/// warning item only while something is wrong. Without Accessibility both
/// event taps are dead (Magic Mouse gestures, 3-finger click-to-quit) and
/// nothing else in the UI says so; the gesture conflict comes and goes as
/// desktops are added and removed. AppDelegate refreshes it from its trust
/// polling, on activation, and every time a menu opens.
@MainActor
final class SetupMonitor: ObservableObject {
    static let shared = SetupMonitor()

    @Published private(set) var axTrusted: Bool
    @Published private(set) var gestureConflict: Bool

    private init() {
        let status = SetupStatus.check()
        axTrusted = status.axTrusted
        gestureConflict = status.gestureConflict
        if gestureConflict {
            AppLog.log("trackpad: macOS is also switching desktops with the 3-finger swipe")
        }
    }

    func refresh() {
        let status = SetupStatus.check()
        if status.axTrusted != axTrusted {
            axTrusted = status.axTrusted
        }
        if status.gestureConflict != gestureConflict {
            gestureConflict = status.gestureConflict
            AppLog.log(gestureConflict
                ? "trackpad: macOS is also switching desktops with the 3-finger swipe"
                : "trackpad: the 3-finger swipe no longer collides with macOS")
        }
    }
}
