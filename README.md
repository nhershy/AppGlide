<p align="center">
  <img src="pics/logo.png" width="160" alt="AppGlide icon — a hand swiping with three fingers">
</p>

# AppGlide

Switch between macOS apps with a 3-finger trackpad swipe, iPad-style. A lightweight menu-bar utility: the windows of the app you glide to come straight to the front — no Cmd-Tab, no Spaces, no full-screen required.

It's made for Mac users who live on a single desktop with overlapping windows — who don't use multiple desktops and never click the green button to full-screen their apps. macOS reserves the 3-finger swipe for exactly those two features and offers nothing for everyone else; AppGlide gives that gesture to the rest of us, switching between the apps themselves.

![The app-switcher ring with Safari selected, above the Apple Music HUD](pics/switcher-and-music-hud.png)

## Download

Grab the DMG from the [latest release](https://github.com/nhershy/AppGlide/releases/latest), open it, and drag AppGlide to Applications. Requires **macOS 15 (Sequoia) or later**. The app is Developer ID–signed and notarized by Apple, so it opens like any other downloaded app — then follow [Setup](#setup-one-time) below to free up the 3-finger gesture and grant permissions.

## Gestures

| Gesture | What it does |
|---|---|
| **Flick** — quick 3-finger swipe left/right | Switches to the next/previous app in one motion. Swipe right goes to the previous (older) app; swipe left goes forward. |
| **Glide (scrub)** — swipe and keep fingers down | Steps through one app per detent of travel, with a haptic tick each step. Reverse direction mid-glide to step back. Nothing is raised while you browse: the selected app activates when you **lift your fingers**. (Settings → Switching can change this to "after a pause", which activates once the selection holds still for the focus delay instead.) |
| **Swipe again** — lift, then put three fingers back down | For an app further along than one pass across the trackpad reaches. The switch waits a moment after the lift (0.4s by default); land three fingers again inside that time and the browse carries on from where it was, as often as you like. The app activates once you lift and stay off. The wait is adjustable in Settings → Switching, down to Off. |
| **Cancel** — pull up or down mid-glide | Backs out: the ring returns to the app you started from and nothing switches. Only after at least one sideways step (a second swipe that continues a browse counts) — a swipe that *starts* downward is still the Music gesture. macOS owns the 3-finger swipe up, so pulling up may also open Mission Control; the switch is cancelled either way. |
| **Wrap** | The ring is circular — keep going in one direction and you'll come back around. |
| **Hover the HUD** | Pins it open (it normally fades after the visible duration, 1.5s by default). It also stays up for as long as a selection is waiting to be switched to. |
| **Click a HUD icon** | Jumps straight to that app and pulls it in next to the current one on the ring, instead of rotating everything. |
| **3-finger click** (while the switcher is up; trackpad only) | Quits the app currently selected in the carousel. |
| **Right-click a HUD icon** (any pointer — mouse or trackpad) | Quits that app. |
| **3-finger swipe down** | Toggles the Apple Music HUD: album art, track info, progress scrubber, volume, previous/play-pause/next, favorite ♥, add to library, add-to-playlist menu (recently picked playlists first), shuffle, repeat, Create Station. Clicking the album art, track, artist, or album opens it in Apple Music. It shares the HUD visible duration; hovering pins it. If the app carousel is visible, it lifts above the music pane. |

The ring's order is persistent: it only re-sorts (most-recently-used first) when you switch apps some other way — Dock, Cmd-Tab, a click — or an app launches or quits. That's what makes "one swipe right, one swipe left" reliably toggle between two apps.

## No trackpad? (clamshell mode)

Hold **⌥ Option and scroll** on a Magic Mouse: horizontal swipes glide the ring exactly like the trackpad gesture, a downward swipe opens the music HUD, and those scrolls never reach the page behind. Releasing the modifier is the mouse's "lift": that is when the selected app activates, with no wait, since you can keep scrolling for as long as the key is held. Resting a finger on the mouse while holding the modifier peeks the HUD without switching. Classic wheel mice work too (⌥ + wheel steps the ring).

The two halves are separate switches in Settings → Magic Mouse: **scroll sideways to switch apps** and **scroll down for Music controls**. Turn the first off and the second on to get the Music HUD from the mouse without the app carousel ever appearing. The modifier (⌥/⌘/⌃) and the scroll travel per switch are set there too. Both HUDs are fully mouse-operable once open — click an icon to jump, click the music controls, hover to pin.

## Setup (one-time)

On first launch AppGlide asks for Accessibility and opens its Settings window, where the **Status** section shows a live check with a shortcut button.

1. **Free up the 3-finger gesture**: System Settings → Trackpad → More Gestures → set "Swipe between full-screen applications" to **Four Fingers** (or Off), and keep Three-Finger Drag off (Accessibility → Motor → Pointer Control → Trackpad Options). Otherwise macOS reacts to the same swipes: with a second desktop or a full-screen app, one swipe switches the desktop *and* the app. AppGlide cannot block the macOS gesture, so it warns instead — in the menu and in Settings — but only while it matters; with a single desktop the two never meet. Four-finger swipes are left alone: AppGlide ignores any touch that turns out to have a fourth finger.
2. **Grant Accessibility** (Privacy & Security → Accessibility): used to tell real windows from phantom ones (apps like Notes keep an invisible window after you close the last one), to unminimize windows when switching, and by the event taps behind Magic Mouse scrolling and 3-finger click-to-quit.
3. **Allow Automation for Music** (prompted on first use of the music HUD): AppGlide controls Apple Music via Apple Events. Recovery lives in Privacy & Security → Automation; the HUD itself shows a shortcut button if permission is missing.

## Settings

Open via the gear on the HUD or the menu-bar icon → Settings…

- **Status** — live Accessibility check, with a button to the right System Settings pane. A second row appears while macOS is also switching desktops with the 3-finger swipe and you have more than one desktop or a full-screen app; it names the Trackpad option to change.
- **Trackpad** — haptic feedback on/off; swipe distance (sensitivity — shorter = more sensitive); glide step distance.
- **Magic Mouse** — modifier + scroll sideways to switch apps (on/off, with scroll distance per switch); modifier + scroll down for Music controls (on/off); modifier choice (⌥/⌘/⌃).
- **Switching** — what raises the selected app: lifting your fingers (default), with how long the lift waits for another swipe (Off → 0.8s), or a pause, with its focus delay (Instant → 1.5s); invert swipe direction; when all of an app's windows are minimized: unminimize on switch, or skip the app entirely.
- **Heads-Up Display** — how long both HUDs stay visible after the last interaction (they always dismiss together); the swipe-down music HUD on/off; whether the "Add to Playlist" menu lists recently picked playlists first or goes alphabetical.
- **General** — pause switching; launch at login.
- **Excluded Apps** — check any app to banish it from the ring and HUD.

The menu-bar icon's menu is deliberately short: pause (the icon dims while paused), launch at login, Settings…, Quit. A warning item appears there only when Accessibility permission is missing, since that silently disables the Magic Mouse gestures and 3-finger click-to-quit, and another while macOS is answering the same 3-finger swipe (see Setup).

## Build & install

Building requires Xcode 26+; the app runs on macOS 15+. App Sandbox is off (required by the private multitouch framework), so this is not App Store distributable; it builds and runs locally with a development signature.

```bash
# Debug
xcodebuild -project AppGlide.xcodeproj -scheme AppGlide -configuration Debug -derivedDataPath build build
open build/Build/Products/Debug/AppGlide.app

# Release → /Applications
xcodebuild -project AppGlide.xcodeproj -scheme AppGlide -configuration Release -derivedDataPath build build
ditto build/Build/Products/Release/AppGlide.app /Applications/AppGlide.app
open /Applications/AppGlide.app
```

`scripts/release.sh` produces the distributable DMG: it archives, exports with Developer ID signing, notarizes with Apple, staples, and packages (one-time `notarytool store-credentials` setup documented in the script).

## How it works

[OpenMultitouchSupport](https://github.com/Kyome22/OpenMultitouchSupport) (a wrapper over the private `MultitouchSupport.framework`) streams raw trackpad touches → `SwipeGestureRecognizer` (pure state machine: 3-finger horizontal detection, detents, finger-flicker grace, lift and cancel) → `GestureMonitor` → `AppSwitcher` (persistent MRU session, commit-on-release activation with a short wait for a second swipe, Accessibility-based window filtering) → `SwitcherOverlay` (non-activating click-through-until-hovered NSPanel drawing the 3D ring HUD). For Magic Mouse touch sensing, `MouseTouchMonitor` dlopens `MultitouchSupport.framework` directly to watch external devices. The Magic Mouse scroll capture and 3-finger click-to-quit each use a session CGEvent tap; no keystrokes are ever synthesized, so Cmd-Tab and AltTab are untouched. Gestures are suppressed while Mission Control is up, and the multitouch listeners rebuild themselves after sleep/wake. The app is `LSUIElement` — menu-bar only, no Dock icon.
