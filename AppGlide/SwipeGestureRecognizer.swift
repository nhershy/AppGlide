//
//  SwipeGestureRecognizer.swift
//  AppGlide
//

import Foundation

/// What an input source (trackpad recognizer, mouse scroll, mouse touch)
/// reports to GestureMonitor.dispatch.
enum GestureEvent {
    case left
    case right
    case down
    /// Not a swipe: 3 fingers resting on the pad — show the carousel without
    /// stepping, so the user can see the ring before gliding.
    case peek
    /// The input let go: the fingers lifted off the trackpad, or the mouse
    /// modifier was released. In lift-to-select mode this is what activates
    /// the selected app.
    case release
    /// A vertical pull (up or down) after at least one step, in the same
    /// touch or in the stroke before a re-grab: back out of the switch and
    /// stay in the current app. Also sent when a step turns out to have
    /// been the start of a four-finger swipe.
    case cancel
}

/// One active contact in normalized trackpad coordinates (origin bottom-left).
/// The recognizer takes these instead of the multitouch package's own type so
/// it has no dependency on it and can be driven with synthetic frames.
struct TouchPoint {
    var x: Float
    var y: Float
}

/// Detects 3-finger horizontal swipe steps from raw multitouch frames.
///
/// A gesture fires its first step after `fireThreshold` of travel, then keeps
/// firing — one step per additional `continuationThreshold` of travel — for as
/// long as the fingers stay down, so a long glide scrubs across several apps.
/// Reversing direction mid-glide steps back. Failing (vertical motion, extra
/// fingers) latches the recognizer inert until every touch lifts.
///
/// Tracking starts at 2 fingers and keeps accumulating through brief 2-finger
/// phases so the staggered landing and lift-off of a fast flick still count
/// toward the threshold — but firing requires that 3 fingers were down, so a
/// plain 2-finger scroll can never trigger, and a scroll that only later gains
/// a third finger has its tally reset before it can fire.
///
/// Every touch that had 3 fingers down ends with exactly one `.release`,
/// whatever happened in between — the lift is tracked apart from the swipe
/// state so a latched failure still reports it.
struct SwipeGestureRecognizer {
    enum Constants {
        static let requiredFingers = 3
        /// Travel needed for the first step, as a fraction of trackpad width.
        static let fireThreshold: Float = 0.08
        /// Additional travel per subsequent step while fingers stay down.
        static let continuationThreshold: Float = 0.10
        /// |accX| must exceed this multiple of |accY| for the motion to count as horizontal.
        static let dominanceRatio: Float = 1.5
        /// Vertical travel beyond which a non-dominant gesture is abandoned.
        static let verticalAbort: Float = 0.10
        /// Downward travel needed to fire the music HUD gesture.
        static let downThreshold: Float = 0.10
        /// MultitouchSupport normalized y grows upward (origin bottom-left),
        /// so a swipe DOWN makes accY negative. Flip to +1 if the DEBUG log
        /// in the vertical branch disproves this.
        static let downwardYSign: Float = -1
        /// Tolerated duration of a momentary finger dropout mid-gesture; also
        /// the longest a 2-finger lead-in still counts as a staggered landing
        /// rather than a scroll, and how long fewer than 3 fingers may remain
        /// before the touch counts as released.
        static let fingerGrace: Duration = .milliseconds(120)
        /// 3 fingers resting this long fires .peek. Not zero: four fingers
        /// never land in the same frame, so a four-finger swipe (macOS's
        /// desktop gesture once it is moved off three) passes through "3
        /// down" on its way, and an instant peek would flash the carousel
        /// on every one of them. Short enough to still feel immediate.
        static let peekDelay: Duration = .milliseconds(80)
        /// While fingers stay down, .peek repeats at this cadence so the HUD's
        /// auto-hide keeps getting extended for the duration of the hold.
        static let peekRepeat: Duration = .milliseconds(500)
    }

    private enum State {
        case idle
        case tracking
        case failed
    }

    private var state: State = .idle
    private var accX: Float = 0
    private var accY: Float = 0
    private var prevMeanX: Float = 0
    private var prevMeanY: Float = 0
    private var prevCount = 0
    private var sawRequiredFingers = false
    private var hasFired = false
    private var trackingStart: ContinuousClock.Instant?
    private var graceDeadline: ContinuousClock.Instant?
    private var threeFingersSince: ContinuousClock.Instant?
    private var lastPeekAt: ContinuousClock.Instant?
    /// 3+ fingers have been down this touch and no .release has gone out yet.
    private var liftArmed = false
    /// Set when the count drops below 3 while armed; passing it is a release
    /// even though a finger or two still rest on the pad.
    private var liftDeadline: ContinuousClock.Instant?

    /// User-tunable thresholds (Settings window); Constants hold the defaults.
    private var firstStepDistance: Float {
        let value = UserDefaults.standard.double(forKey: PrefKey.swipeDistance)
        return value > 0 ? Float(value) : Constants.fireThreshold
    }

    private var glideStepDistance: Float {
        let value = UserDefaults.standard.double(forKey: PrefKey.glideStepDistance)
        return value > 0 ? Float(value) : Constants.continuationThreshold
    }

    /// `touches` are the contacts currently on the pad; `now` is injectable
    /// so the state machine can be replayed deterministically. `browseOpen`
    /// says a selection is already waiting to activate (an earlier stroke
    /// stepped the ring and its switch is on hold): a vertical pull then
    /// cancels even though this touch has not stepped yet.
    mutating func consume(
        _ touches: [TouchPoint],
        browseOpen: Bool = false,
        now: ContinuousClock.Instant = .now
    ) -> GestureEvent? {
        let count = touches.count

        if count == 0 {
            let lifted = liftArmed
            reset()
            return lifted ? .release : nil
        }

        if count >= Constants.requiredFingers {
            liftArmed = true
            liftDeadline = nil
        } else if liftArmed {
            if let deadline = liftDeadline {
                if now > deadline {
                    // Two fingers lifted and one stayed (to move the pointer,
                    // say): the 3-finger touch is over. The swipe state
                    // machine reaches the same verdict on this frame.
                    liftArmed = false
                    liftDeadline = nil
                    state = .failed
                    return .release
                }
            } else {
                liftDeadline = now + Constants.fingerGrace
            }
        }

        switch state {
        case .idle:
            if count > Constants.requiredFingers {
                state = .failed
            } else if count >= 2 {
                state = .tracking
                trackingStart = now
                sawRequiredFingers = count == Constants.requiredFingers
                prevMeanX = mean(touches.map(\.x))
                prevMeanY = mean(touches.map(\.y))
                prevCount = count
                accX = 0
                accY = 0
                graceDeadline = nil
            }

        case .tracking:
            if count > Constants.requiredFingers {
                state = .failed
                // A fourth finger this soon after the third is the tail of a
                // staggered four-finger landing: someone else's gesture. A
                // fast flick can get a step out before that finger registers,
                // so take the step back. A later extra contact (a palm, a
                // thumb during a 3-finger click) only freezes the glide, as
                // it always has — cancelling there would end the browse under
                // a click-to-quit and let the click through.
                if hasFired, let since = threeFingersSince, now - since <= Constants.fingerGrace {
                    return .cancel
                }
                return nil
            }
            if count == 1 {
                // Mid-lift with one finger left: pause, fail once grace expires.
                prevCount = 1
                if let deadline = graceDeadline {
                    if now > deadline { state = .failed }
                } else {
                    graceDeadline = now + Constants.fingerGrace
                }
                return nil
            }

            if count == Constants.requiredFingers {
                graceDeadline = nil
                if !sawRequiredFingers {
                    sawRequiredFingers = true
                    // A long 2-finger lead-in was a scroll, not a staggered
                    // landing — its travel must not count toward the swipe.
                    if let start = trackingStart, now - start > Constants.fingerGrace {
                        accX = 0
                        accY = 0
                    }
                }
            } else if sawRequiredFingers {
                // A finger lifted: keep accumulating within the grace window.
                if let deadline = graceDeadline {
                    if now > deadline {
                        state = .failed
                        return nil
                    }
                } else {
                    graceDeadline = now + Constants.fingerGrace
                }
            }

            let meanX = mean(touches.map(\.x))
            let meanY = mean(touches.map(\.y))
            // Deltas are only valid between consecutive frames with the same
            // finger count; a count change shifts the mean without real motion.
            if prevCount == count {
                accX += meanX - prevMeanX
                accY += meanY - prevMeanY
            }
            prevMeanX = meanX
            prevMeanY = meanY
            prevCount = count

            guard sawRequiredFingers else { return nil }
            if count == Constants.requiredFingers {
                threeFingersSince = threeFingersSince ?? now
            }
            if abs(accY) > Constants.verticalAbort,
               abs(accX) <= Constants.dominanceRatio * abs(accY) {
                // Vertical gesture. Either way latch .failed so neither
                // horizontal steps nor a second vertical event can fire until
                // every touch lifts.
                state = .failed
                let verticalDominant = abs(accY) > Constants.dominanceRatio * abs(accX)
                if hasFired || browseOpen {
                    // After a step — in this touch, or in the stroke before
                    // a re-grab — a clear pull up or down backs out of the
                    // switch. Diagonal mush only freezes the glide.
                    return verticalDominant ? .cancel : nil
                }
                // Before any step: downward-dominant fires .down once; upward
                // belongs to Mission Control — fail silently.
                let firesDown = verticalDominant
                    && Constants.downwardYSign * accY >= Constants.downThreshold
                return firesDown ? .down : nil
            } else {
                let threshold = hasFired ? glideStepDistance : firstStepDistance
                if abs(accX) >= threshold,
                   abs(accX) > Constants.dominanceRatio * abs(accY) {
                    let direction: GestureEvent = accX < 0 ? .left : .right
                    // Keep the remainder so detents stay evenly spaced during
                    // a continuous glide; verticality is judged per segment.
                    accX += accX < 0 ? threshold : -threshold
                    accY = 0
                    hasFired = true
                    return direction
                }
                // No step this frame: 3 fingers resting past the dwell shows
                // the carousel (and keeps it alive for the duration of the hold).
                if count == Constants.requiredFingers,
                   let since = threeFingersSince,
                   now - since >= Constants.peekDelay,
                   lastPeekAt.map({ now - $0 >= Constants.peekRepeat }) ?? true {
                    lastPeekAt = now
                    return .peek
                }
            }

        case .failed:
            break
        }
        return nil
    }

    private mutating func reset() {
        self = SwipeGestureRecognizer()
    }

    private func mean(_ values: [Float]) -> Float {
        values.reduce(0, +) / Float(values.count)
    }
}
