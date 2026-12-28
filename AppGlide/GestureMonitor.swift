//
//  GestureMonitor.swift
//  AppGlide
//

import AppKit
import Foundation
import OpenMultitouchSupport

/// nonisolated: pure constants, also read on the multitouch thread by
/// MouseTouchMonitor's frame callback.
nonisolated enum PrefKey {
    static let isPaused = "isPaused"
    static let reverseDirection = "reverseDirection"
    static let minimizedAppBehavior = "minimizedAppBehavior"
    static let swipeDistance = "swipeDistance"
    static let glideStepDistance = "glideStepDistance"
    static let focusDelay = "focusDelay"
    /// Not "activationMode": that key belonged to a removed feature and can
    /// still hold a stale value in existing plists.
    static let commitTrigger = "commitTrigger"
    static let regrabWindow = "regrabWindow"
    static let hudDuration = "hudDuration"
    static let hapticsEnabled = "hapticsEnabled"
    static let excludedBundleIDs = "excludedBundleIDs"
    static let musicHUDEnabled = "musicHUDEnabled"
    static let playlistSortOrder = "playlistSortOrder"
    static let recentPlaylistPicks = "recentPlaylistPicks"
    /// Mouse app switching only (sideways scroll + finger-rest peek). The key
    /// predates the split from mouseMusicEnabled, hence the broad name.
    static let mouseScrollEnabled = "mouseScrollEnabled"
    /// Modifier + scroll down toggles the music HUD, independent of switching.
    static let mouseMusicEnabled = "mouseMusicEnabled"
    static let mouseScrollModifier = "mouseScrollModifier"
    static let mouseStepDistance = "mouseStepDistance"
    static let hasShownSetup = "hasShownSetup"
    static let loginItemPath = "loginItemRegisteredPath"
}

extension Notification.Name {
    /// Posted by SettingsView when the excluded-apps set changes; AppSwitcher
    /// invalidates the live session so the ring drops the app immediately.
    static let appGlideExclusionsChanged = Notification.Name("appGlideExclusionsChanged")
}

/// What to do with apps whose windows are all minimized.
enum MinimizedAppBehavior: String {
    /// Keep them in the rotation; switching restores their frontmost window.
    case restore
    /// Leave them out of the rotation and legend, like window-less apps.
    case skip

    static func current(_ defaults: UserDefaults = .standard) -> MinimizedAppBehavior {
        MinimizedAppBehavior(rawValue: defaults.string(forKey: PrefKey.minimizedAppBehavior) ?? "") ?? .restore
    }
}

/// What activates the app the carousel is resting on.
nonisolated enum CommitTrigger: String {
    /// Letting go: fingers lift off the trackpad, or the mouse modifier is
    /// released. Nothing is raised while browsing.
    case release
    /// The selection holding still for the focus delay.
    case delay

    static func current(_ defaults: UserDefaults = .standard) -> CommitTrigger {
        CommitTrigger(rawValue: defaults.string(forKey: PrefKey.commitTrigger) ?? "") ?? .release
    }
}

/// Stabilization delay for CommitTrigger.delay: how long the selection must
/// rest on an app before it activates. 0 = instant (legacy commit-on-settle
/// behavior). Shared by AppSwitcher (commit timer), SwitcherOverlay
/// (auto-hide clamp), and SettingsView (slider default).
nonisolated enum FocusDelayPref {
    static let defaultSeconds: Double = 0.75

    static func seconds(_ defaults: UserDefaults = .standard) -> Double {
        // object(forKey:), not double(forKey:) — a stored 0 is a legitimate
        // value ("instant"), not "unset".
        max(0, (defaults.object(forKey: PrefKey.focusDelay) as? Double) ?? defaultSeconds)
    }
}

/// CommitTrigger.release, trackpad only: how long a lift waits before it
/// switches, so the fingers can come back down for another stroke when one
/// pass across the pad doesn't reach the app. 0 = off (switch on the lift).
/// Shared by AppSwitcher (the wait) and SettingsView (slider default).
nonisolated enum RegrabPref {
    static let defaultSeconds: Double = 0.4

    static func seconds(_ defaults: UserDefaults = .standard) -> Double {
        // object(forKey:), not double(forKey:) — a stored 0 means "off".
        max(0, (defaults.object(forKey: PrefKey.regrabWindow) as? Double) ?? defaultSeconds)
    }
}

/// Consumes the global multitouch stream and forwards recognized swipes to the switcher.
final class GestureMonitor {
    private enum Constants {
        /// NSWorkspace.didWake fires before the built-in trackpad re-enumerates;
        /// OpenMultitouchSupport rebinds its MTDevice exactly then and can latch
        /// a dead handle, killing the touch stream until the listener is torn
        /// down and rebuilt. Successive delays: restart at ~3s (pad usually
        /// back) and ~10s (backstop — MTDeviceIsAvailable can still be false at
        /// 3s, which makes a restart silently no-op).
        static let wakeRestartDelays: [Duration] = [.seconds(3), .seconds(7)]
    }

    /// Fired on a 3-finger swipe down (music HUD toggle); wired by AppDelegate.
    var onMusicGesture: (() -> Void)?

    /// Live count of fingers on the built-in trackpad, updated every frame.
    /// ClickCloseMonitor reads it to tell a 3-finger close click from a
    /// normal click (both arrive as plain leftMouseDown events).
    private(set) var trackpadFingersDown = 0

    private let switcher: AppSwitcher
    private var recognizer = SwipeGestureRecognizer()
    /// The trackpad stepped the ring and its lift hasn't arrived yet. If the
    /// stream is torn down in that window the lift never will, so stop()
    /// backs the browse out instead of leaving it (and the HUD pin) hanging.
    private var trackpadGlideOpen = false
    private var task: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var wakeRecoveryTask: Task<Void, Never>?

    init(switcher: AppSwitcher) {
        self.switcher = switcher
    }

    func start() {
        guard task == nil else { return }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleWakeRecovery() }
            }
        }
        if !OMSManager.shared.startListening() {
            AppLog.log("failed to start multitouch listener")
        }
        task = Task { [weak self] in
            for await frame in OMSManager.shared.touchDataStream {
                guard let self else { break }
                self.handle(frame)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        trackpadFingersDown = 0
        // Fingers down at lid close never see their lift frame; drop any
        // latched tracking/failed state so the rebuilt stream starts clean.
        recognizer = SwipeGestureRecognizer()
        if trackpadGlideOpen {
            trackpadGlideOpen = false
            switcher.cancelBrowse(feedback: false)
        }
        OMSManager.shared.stopListening()
        // wakeObserver stays registered: stop() is also the first half of
        // restart(), and the only unconditional stop is at app termination.
    }

    /// Each wake replaces any pending recovery so rapid sleep/wake cycles
    /// never stack restarts and delays count from the latest wake.
    private func scheduleWakeRecovery() {
        AppLog.log("trackpad: system woke, scheduling multitouch stream restarts")
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = Task { [weak self] in
            var elapsed = Duration.zero
            for delay in Constants.wakeRestartDelays {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                elapsed += delay
                self.restart(reason: "post-wake T+\(elapsed)")
            }
        }
    }

    /// Full teardown/rebuild of the OMS listener: dropping the last listener
    /// makes the vendored manager MTDeviceStop/Release its device, re-adding
    /// runs a fresh MTDeviceCreateDefault — the in-process equivalent of
    /// relaunching the app. Never cancels wakeRecoveryTask (that task is the
    /// caller).
    private func restart(reason: String) {
        AppLog.log("trackpad: restarting multitouch stream (\(reason))")
        stop()
        start()
        AppLog.log("trackpad: restart done, listening=\(OMSManager.shared.isListening)")
    }

    private func handle(_ frame: [OMSTouchData]) {
        let active = frame
            .filter { $0.state == .touching || $0.state == .making }
            .map { TouchPoint(x: $0.position.x, y: $0.position.y) }
        trackpadFingersDown = active.count
        // Three fingers back on the pad while the last lift is still waiting
        // to switch: hold it, the browse goes on. Same count that arms the
        // recognizer's .release, so this touch is certain to end in one —
        // and the browse is open again for stop() in the meantime.
        if active.count >= SwipeGestureRecognizer.Constants.requiredFingers,
           switcher.holdPendingRelease() {
            trackpadGlideOpen = true
        }
        guard let event = recognizer.consume(active, browseOpen: switcher.hasPendingRelease) else { return }
        switch event {
        case .left, .right: trackpadGlideOpen = true
        case .release, .cancel: trackpadGlideOpen = false
        case .down, .peek: break
        }
        dispatch(event, fromTrackpad: true)
    }

    /// Shared routing for every input source (trackpad recognizer, mouse
    /// scroll): applies the pause/music/invert prefs in exactly one place.
    /// `fromTrackpad` marks a release as a finger lift, the only kind that
    /// waits for a re-grab; the mouse's modifier release switches at once.
    func dispatch(_ event: GestureEvent, fromTrackpad: Bool = false) {
        // Endings run ahead of the pause and Mission Control guards: a
        // browse that is already open must always be able to close, or its
        // pending selection (and the HUD pin it holds) would be stranded.
        if event == .cancel {
            switcher.cancelBrowse()
            return
        }
        if event == .release {
            // Every 3-finger touch ends in a release; only one with a
            // selection waiting is worth a Mission Control lookup.
            guard switcher.hasPendingRelease else { return }
            if MissionControlDetector.isActive() {
                // The user went to Mission Control mid-glide; raising an
                // app underneath it would yank them back out.
                switcher.cancelBrowse(feedback: false)
            } else {
                switcher.commitOnRelease(waitForRegrab: fromTrackpad)
            }
            return
        }

        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: PrefKey.isPaused) else { return }
        // While Mission Control is up, every gesture belongs to it — most
        // importantly the swipe-down that dismisses it must not open the
        // music HUD.
        guard !MissionControlDetector.isActive() else { return }

        if event == .peek {
            switcher.peek()
            return
        }
        if event == .down {
            guard defaults.object(forKey: PrefKey.musicHUDEnabled) as? Bool ?? true else { return }
            onMusicGesture?()
            return
        }

        // Swipe right → previous/older app (step +1), swipe left → newer (step -1).
        var step = event == .right ? 1 : -1
        if defaults.bool(forKey: PrefKey.reverseDirection) {
            step = -step
        }
        switcher.handleSwipe(step: step)
    }
}
