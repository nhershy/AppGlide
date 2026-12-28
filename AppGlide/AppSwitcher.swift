//
//  AppSwitcher.swift
//  AppGlide
//

import AppKit
import ApplicationServices

/// Maintains the MRU app order and cycles a persistent spatial strip: the
/// frozen MRU snapshot and cursor survive pauses of any length, so left/right
/// stay stable directions (swipe left to an app, swipe right later to return).
/// The strip only rebuilds — in then-current MRU order — when the user switches
/// apps by other means (Dock, Cmd-Tab, click) or an app launches or quits.
final class AppSwitcher: NSObject {
    private enum Constants {
        /// Fallback when the shared "stays visible" pref is unset — matches
        /// MusicOverlay.autoHideDelay so both HUDs default identically.
        static let overlayHideDelay: Duration = .seconds(1.5)
        /// Instant mode (focus delay 0) only: a swipe this soon after the
        /// previous one is part of a glide, so its activation is deferred by
        /// settleDelay instead of committing immediately.
        static let rapidSwipeWindow: Duration = .milliseconds(350)
        static let settleDelay: Duration = .milliseconds(250)
    }

    private struct Session {
        /// Frozen MRU snapshot, [0] = most recent. Never re-reads mruPIDs;
        /// only a HUD click reorders it (jumpToApp).
        var apps: [NSRunningApplication]
        var index: Int
    }

    private var mruPIDs: [pid_t] = []
    private var session: Session?
    private let overlay = SwitcherOverlay(autoHideDelay: Constants.overlayHideDelay)
    /// Set before we activate an app ourselves so the resulting didActivate
    /// notification doesn't kill the live session; any other activation
    /// (Dock, Cmd-Tab, click) must end it.
    private var pendingActivationPID: pid_t?
    /// Set when we quit the frontmost app: macOS then activates some other
    /// app on its own, and that activation must not end the browsing session.
    private var suppressActivationEndUntil: ContinuousClock.Instant?
    private var lastSwipeAt: ContinuousClock.Instant?
    private var commitTask: Task<Void, Never>?
    /// Lift-to-select: the cursor has moved and is waiting for the input to
    /// let go (fingers lift / modifier release) before anything activates.
    /// Stays set through the re-grab wait that follows a trackpad lift —
    /// commitTask is that wait's timer, and is non-nil in this mode only
    /// then. While set, both HUDs stay pinned, so a selection that is about
    /// to be raised is always on screen — pending implies visible.
    private var pendingRelease = false {
        didSet {
            guard pendingRelease != oldValue else { return }
            HUDHoverState.shared.setHovering(pendingRelease, for: "pendingRelease")
        }
    }
    private let clock = ContinuousClock()

    var hasPendingRelease: Bool { pendingRelease }

    override init() {
        super.init()
        overlay.onSelectApp = { [weak self] pid in self?.jumpToApp(pid) }
        overlay.onCloseApp = { [weak self] pid in self?.closeApp(pid) }
        // The gear dismisses the carousel for Settings; a selection still
        // waiting on a release must not then activate over that window.
        overlay.onDismiss = { [weak self] in self?.cancelBrowse(feedback: false) }
        seedMRU()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self,
            selector: #selector(workspaceDidActivateApp(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(workspaceDidTerminateApp(_:)),
            name: NSWorkspace.didTerminateApplicationNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(exclusionsDidChange),
            name: .appGlideExclusionsChanged,
            object: nil
        )
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func exclusionsDidChange() {
        // Rebuild the ring on the next swipe so exclusions apply immediately.
        invalidateSession()
    }

    /// Accessibility granted after launch: any current strip was built with
    /// the over-inclusive CG fallback; rebuild it on the next invocation.
    func accessibilityTrustDidChange() {
        invalidateSession()
    }

    /// Drop the strip so the next invocation rebuilds it, along with
    /// anything still waiting to activate from it.
    private func invalidateSession() {
        session = nil
        commitTask?.cancel()
        commitTask = nil
        pendingRelease = false
        overlay.hide()
    }

    /// Show the ring at its current state without stepping — fired when
    /// 3 fingers rest on the trackpad. Repeated peeks while the fingers stay
    /// down keep extending the HUD's auto-hide.
    func peek() {
        pruneStaleSessionApps()
        if session == nil {
            session = makeSession()
        }
        guard let s = session else { return }
        overlay.show(apps: s.apps, selectedIndex: s.index)
    }

    /// step: +1 = older in MRU, -1 = newer. Wraps around at the ends.
    ///
    /// Swipes only move the cursor and HUD, so browsing raises one app
    /// instead of every app passed along the way. What activates the
    /// selection depends on CommitTrigger: by default the input letting go
    /// (commitOnRelease); otherwise the selection resting for the focus-delay
    /// pref, where 0 is the legacy behavior — an isolated swipe commits
    /// instantly and only rapid glides defer.
    func handleSwipe(step: Int) {
        pendingActivationPID = nil
        pruneStaleSessionApps()
        if session == nil {
            session = makeSession()
        }
        guard var s = session else { return }
        let count = s.apps.count
        let target: Int
        if s.index < 0 {
            // Frontmost app wasn't eligible: enter the strip from the matching end.
            target = step > 0 ? 0 : count - 1
        } else {
            target = ((s.index + step) % count + count) % count
        }
        guard !s.apps[target].isTerminated else {
            session = s
            return
        }
        s.index = target
        session = s

        // Commit decision runs before overlay.show so scheduleAutoHide sees
        // accurate pending-commit state.
        let now = clock.now
        let isRapidGlide = lastSwipeAt.map { now - $0 < Constants.rapidSwipeWindow } ?? false
        lastSwipeAt = now
        commitTask?.cancel()
        commitTask = nil
        if CommitTrigger.current() == .release {
            // No timer: the release (or a cancel) decides.
            pendingRelease = true
        } else {
            pendingRelease = false  // the mode was switched mid-browse
            let delaySeconds = FocusDelayPref.seconds()
            if delaySeconds > 0 {
                scheduleCommit(after: .seconds(delaySeconds))
            } else if isRapidGlide {
                // Instant mode still defers mid-glide steps so a fast glide
                // raises one app, not every app passed along the way.
                scheduleCommit(after: Constants.settleDelay)
            } else {
                commitSelection()
            }
        }

        overlay.show(apps: s.apps, selectedIndex: s.index)
        if Self.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    /// The input let go. In lift-to-select mode this is what activates the
    /// selection; otherwise nothing is waiting and it's a no-op.
    ///
    /// `waitForRegrab` (a trackpad lift) defers the activation by the
    /// re-grab window: one stroke across the pad can't reach far down a
    /// long ring, and the lift between two strokes must not switch. The
    /// selection stays pending — HUD pinned, cancel and click-to-quit live —
    /// until the window runs out or holdPendingRelease() stops it.
    func commitOnRelease(waitForRegrab: Bool = false) {
        guard pendingRelease else { return }
        let window = waitForRegrab ? RegrabPref.seconds() : 0
        commitTask?.cancel()
        commitTask = nil
        guard window > 0 else {
            commitSelection()
            return
        }
        commitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(window))
            guard !Task.isCancelled, let self else { return }
            if MissionControlDetector.isActive() {
                // Same rule as the lift itself: never raise an app under
                // Mission Control.
                self.cancelBrowse(feedback: false)
            } else {
                self.commitSelection()
            }
        }
    }

    /// Three fingers are back on the trackpad. If the last lift is still
    /// inside its re-grab window, stop the clock: the browse continues and
    /// this touch's own lift decides. Returns whether there was one to hold.
    func holdPendingRelease() -> Bool {
        guard pendingRelease, commitTask != nil else { return false }
        commitTask?.cancel()
        commitTask = nil
        AppLog.log("re-grab: fingers back down, switch held")
        return true
    }

    /// Back out of an uncommitted browse: the cursor returns to the app
    /// that is actually frontmost and the carousel dismisses. A no-op when
    /// nothing is waiting to activate, so a stray cancel never disturbs a
    /// settled ring.
    func cancelBrowse(feedback: Bool = true) {
        guard pendingRelease || commitTask != nil else { return }
        commitTask?.cancel()
        commitTask = nil
        if var s = session {
            // -1 (frontmost not in the ring) matches makeSession's convention.
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            s.index = s.apps.firstIndex { $0.processIdentifier == frontPID } ?? -1
            session = s
            if overlay.isShowing {
                // Rotate the ring home while it fades, so the dismissal
                // reads as "back where you started". Done before the pin
                // clears: show() must not start a fresh auto-hide countdown.
                overlay.show(apps: s.apps, selectedIndex: s.index)
            }
        }
        pendingRelease = false
        overlay.hide()
        if feedback, Self.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    private static var hapticsEnabled: Bool {
        UserDefaults.standard.object(forKey: PrefKey.hapticsEnabled) as? Bool ?? true
    }

    private func scheduleCommit(after delay: Duration) {
        commitTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.commitSelection()
        }
    }

    /// True while the carousel is live on screen — the window in which a
    /// 3-finger click quits the selection (and gets swallowed).
    var isBrowsing: Bool { session != nil && overlay.isShowing }

    /// 3-finger click while browsing: quit the selected app, keep browsing.
    func closeSelected() {
        guard let s = session, s.apps.indices.contains(s.index) else { return }
        closeApp(s.apps[s.index].processIdentifier)
    }

    /// Quit an app from the ring (3-finger click or a right-clicked icon).
    /// Optimistic: the icon leaves the ring immediately; if the app survives
    /// (unsaved-changes sheet), the next session rebuild restores it.
    func closeApp(_ pid: pid_t) {
        guard isBrowsing, var s = session,
              let idx = s.apps.firstIndex(where: { $0.processIdentifier == pid }) else { return }
        let app = s.apps[idx]
        guard app.bundleIdentifier != "com.apple.finder" else { return }
        // Quitting ends the pending switch too: the neighbour that slides
        // into the slot was never chosen, so a lift must not raise it.
        commitTask?.cancel()
        commitTask = nil
        pendingRelease = false
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            // macOS auto-activates another app when the frontmost one exits;
            // that activation must not end the browsing session.
            suppressActivationEndUntil = clock.now + .seconds(2)
        }
        if !app.terminate() {
            AppLog.log("terminate() refused for \(app.bundleIdentifier ?? "?")")
        }
        s.apps.remove(at: idx)
        if s.apps.count <= 1 {
            // The ring layout and makeSession both need at least 2 apps.
            session = nil
            overlay.hide()
            return
        }
        if idx < s.index { s.index -= 1 }
        s.index = min(s.index, s.apps.count - 1)  // index -1 (no eligible frontmost) survives
        session = s
        overlay.show(apps: s.apps, selectedIndex: s.index)
        if Self.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    /// HUD icon clicked: instead of rotating the whole ring to the clicked
    /// app, pull it out of its slot and insert it beside the currently focused
    /// app, then focus it — so the rest of the ring barely moves.
    private func jumpToApp(_ pid: pid_t) {
        guard var s = session,
              let clicked = s.apps.firstIndex(where: { $0.processIdentifier == pid }) else { return }
        commitTask?.cancel()
        commitTask = nil
        pendingRelease = false
        if clicked != s.index {
            let app = s.apps.remove(at: clicked)
            let insertAt = clicked > s.index ? s.index : s.index - 1
            s.apps.insert(app, at: insertAt)
            s.index = insertAt
        }
        session = s
        overlay.show(apps: s.apps, selectedIndex: s.index)
        if Self.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
        let app = s.apps[s.index]
        guard !app.isTerminated else { return }
        activate(app)
    }

    private func commitSelection() {
        commitTask = nil
        // Whatever was waiting on a release is being settled right here.
        pendingRelease = false
        guard let s = session, s.apps.indices.contains(s.index) else { return }
        let app = s.apps[s.index]
        guard !app.isTerminated,
              NSWorkspace.shared.frontmostApplication?.processIdentifier != app.processIdentifier else {
            return
        }
        activate(app)
    }

    // MARK: - Workspace notifications

    @objc private func workspaceDidActivateApp(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        mruPIDs.removeAll { $0 == pid }
        mruPIDs.insert(pid, at: 0)
        if pid == pendingActivationPID {
            pendingActivationPID = nil
        } else if let until = suppressActivationEndUntil, clock.now < until {
            // Side effect of quitting the frontmost app, not a user switch.
            suppressActivationEndUntil = nil
        } else {
            // User switched apps some other way (Dock, Cmd-Tab, click); a
            // pending glide commit must not override their choice.
            invalidateSession()
        }
    }

    @objc private func workspaceDidTerminateApp(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        let pid = app.processIdentifier
        mruPIDs.removeAll { $0 == pid }
        if let s = session, !s.apps.contains(where: { $0.processIdentifier == pid }) {
            // The strip already reflects the quit (we initiated it via
            // closeApp); keep browsing.
            return
        }
        // The strip contains a dead app now; rebuild it on the next swipe.
        invalidateSession()
    }

    // MARK: - Session construction

    private func seedMRU() {
        var pids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map(\.processIdentifier)
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let i = pids.firstIndex(of: front) {
            pids.remove(at: i)
            pids.insert(front, at: 0)
        }
        mruPIDs = pids
    }

    private func makeSession() -> Session? {
        // AX gives the accurate answer (phantom retained windows are excluded,
        // minimized and Cmd-H-hidden ones included) but needs the Accessibility
        // permission; without it, fall back to the over-inclusive CG filter.
        let axTrusted = AXIsProcessTrusted()
        let skipMinimized = MinimizedAppBehavior.current() == .skip
        let excluded = Set(UserDefaults.standard.stringArray(forKey: PrefKey.excludedBundleIDs) ?? [])
        let windowPIDs = axTrusted ? [] : Self.pidsOwningWindows()
        let byPID = Dictionary(
            NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let apps = mruPIDs.compactMap { byPID[$0] }.filter {
            $0.activationPolicy == .regular
                && !$0.isTerminated
                && $0.processIdentifier != ownPID
                && !excluded.contains($0.bundleIdentifier ?? "")
                && (axTrusted
                        ? Self.axHasWindows($0.processIdentifier, skippingMinimizedOnly: skipMinimized)
                        : windowPIDs.contains($0.processIdentifier))
        }
        AppLog.log("session built (\(axTrusted ? "AX" : "CG fallback")): \(apps.count) apps")
        guard apps.count > 1 else { return nil }
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // index -1 when the frontmost app has no eligible windows: a swipe
        // toward older then lands on apps[0], a swipe toward newer no-ops.
        let index = apps.firstIndex { $0.processIdentifier == frontPID } ?? -1
        return Session(apps: apps, index: index)
    }

    /// Closing an app's last window fires no workspace notification, so a
    /// dormant session can still hold windowless apps. When the carousel is
    /// invoked with the HUD off screen, drop them — apps are only removed,
    /// never reordered or added, so the frozen MRU order survives. Mid-browse
    /// steps (HUD showing) skip the AX round-trips entirely. AX-only: the CG
    /// fallback can't tell phantom windows from real ones anyway.
    private func pruneStaleSessionApps() {
        guard var s = session, !overlay.isShowing, AXIsProcessTrusted() else { return }
        let skipMinimized = MinimizedAppBehavior.current() == .skip
        let kept = s.apps.filter {
            !$0.isTerminated
                && Self.axHasWindows($0.processIdentifier, skippingMinimizedOnly: skipMinimized)
        }
        guard kept.count != s.apps.count else { return }
        AppLog.log("session pruned: dropped \(s.apps.count - kept.count) windowless app(s)")
        guard kept.count > 1 else {
            // Below the 2-app floor; the caller rebuilds via makeSession.
            session = nil
            return
        }
        let selectedPID = s.apps.indices.contains(s.index) ? s.apps[s.index].processIdentifier : nil
        if let selectedPID, let i = kept.firstIndex(where: { $0.processIdentifier == selectedPID }) {
            s.index = i
        } else {
            // The selected app itself lost its windows: fall back to
            // makeSession's convention — frontmost if eligible, else -1.
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            s.index = kept.firstIndex { $0.processIdentifier == frontPID } ?? -1
        }
        s.apps = kept
        session = s
    }

    /// The app's Accessibility window list. Visible, minimized, and
    /// Cmd-H-hidden windows all appear there; ordered-out "phantom" windows
    /// apps retain after closing do not — a distinction CGWindowList cannot
    /// make (identical alpha/bounds/store type).
    private static func axWindows(_ pid: pid_t) -> [AXUIElement] {
        let appElement = AXUIElementCreateApplication(pid)
        // Don't let one hung app stall the swipe (default timeout is seconds).
        AXUIElementSetMessagingTimeout(appElement, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return []
        }
        return windows
    }

    private static func axIsMinimized(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &value) == .success,
              let number = value as? NSNumber else {
            return false
        }
        return number.boolValue
    }

    private static func axHasWindows(_ pid: pid_t, skippingMinimizedOnly skip: Bool) -> Bool {
        let windows = axWindows(pid)
        guard !windows.isEmpty else { return false }
        guard skip else { return true }
        return windows.contains { !axIsMinimized($0) }
    }

    /// If every window of the app is minimized, restore the frontmost one so
    /// switching actually brings content on screen.
    private static func restoreMinimizedWindowIfNeeded(_ pid: pid_t) {
        let windows = axWindows(pid)
        guard let first = windows.first, windows.allSatisfy({ axIsMinimized($0) }) else { return }
        AXUIElementSetAttributeValue(first, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }

    /// Fallback when Accessibility isn't granted: PIDs owning at least one
    /// normal-layer window. Over-inclusive (counts phantom retained windows)
    /// but needs no TCC permission.
    private static func pidsOwningWindows() -> Set<pid_t> {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let info = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var pids = Set<pid_t>()
        for window in info where (window[kCGWindowLayer as String] as? Int) == 0 {
            if let pid = window[kCGWindowOwnerPID as String] as? pid_t {
                pids.insert(pid)
            }
        }
        return pids
    }

    // MARK: - Activation

    private func activate(_ app: NSRunningApplication) {
        pendingActivationPID = app.processIdentifier
        if app.isHidden {
            app.unhide()
        }
        if MinimizedAppBehavior.current() == .restore, AXIsProcessTrusted() {
            Self.restoreMinimizedWindowIfNeeded(app.processIdentifier)
        }
        var activated = app.activate(from: .current, options: [.activateAllWindows])
        if !activated {
            // Cooperative activation can refuse requests from a never-active
            // accessory app; the legacy call still works from the background.
            activated = app.activate(options: [.activateAllWindows])
        }
        if !activated {
            pendingActivationPID = nil
        }
    }
}
