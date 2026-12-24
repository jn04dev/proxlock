# Popover redesign (proposal)

**Status: a proposal. Nothing here is built, and the owner has not signed off on the look yet.** Check with them before you implement it.

Open [`popover.html`](popover.html) in a browser to try it: drag the handles, and move the phone to see the Mac lock and unlock. It is a mock-up of the behaviour, not code to port. The app is native AppKit (`Sources/ProxLockUI`).

| Screen | |
| --- | --- |
| Main | [`main.png`](main.png) |
| Settings open | [`settings.png`](settings.png) |
| Different limits by time | [`schedule.png`](schedule.png) |
| Suggested limits, dark mode | [`suggested-limits.png`](suggested-limits.png) |
| When something needs fixing | [`needs-attention.png`](needs-attention.png) |

## What changes

| Today | Proposed |
| --- | --- |
| Signal meter plus separate Lock and Unlock sliders | One bar with both limits, the gap between them and the live signal |
| Status pill next to the iPhone name | The status is the headline: Nearby, Locking in 3 s, Locked, Paused. The iPhone name sits below it |
| Active / 1h / Paused control, always visible | A pause button. "For 1 hour" and "Until I resume" appear once paused |
| Bluetooth, Access and Password chips, always visible | A message with one button, only when something needs fixing |
| iPhone menu with Scan and Forget buttons | "Phone" row that opens the picker, with scanning and forgetting inside it |
| Delay slider | "Wait before locking" row |
| Lock + Sleep / Screensaver control | "When I leave" row |
| Password chip and Keychain Password "Clear" button | "Login password" row to set, change or clear it |
| Activity Guard | "Stay unlocked while I'm typing" |
| Manual-Lock Guard | "Respect locking by hand" |
| Launch at Login | "Open at login" |
| Update button | "Check for updates" |

## The bar

- It runs from −100 dBm (far away) on the left to −35 dBm (at the desk) on the right.
- Dragging a handle moves one limit. Dragging the gap moves both and keeps their distance.
- Below the bar: "Lock below", "Gap" and "Unlock above", with their values.
- Each handle needs a VoiceOver label and value, and moves 1 dBm per arrow key press.

## Keep these rules from the current app

- `ProxLockConfig` owns the ranges: lock −95 to −50, unlock −90 to −40, at least 5 dB apart.
- A drag is a preview, always worked out from the limits it began with, and saved once on release. Dragging one limit past the other and back must leave the other where it was.
- The Mac must not lock during a drag (`setThresholdDragActive`), including when the popover closes mid-drag.
- Scan for nearby devices only while the iPhone picker is visible.
- Every warning the popover shows today needs a place in the new message area: failed unlocks, a rejected password, a screen saver that did not lock, Bluetooth pairing and failed updates.

## Later: limits by time and suggested limits

The screens show where these would go. Both also need work in `ProxLockCore`, and both are optional, so build the popover first.

- **Limits by time:** one time window with its own limits, and the normal limits outside it. A window may cross midnight.
- **Suggested limits:** count how strong the signal is while someone is using the Mac, and suggest limits just below that.
  - Store counts per signal strength only, on this Mac, with no times.
  - Suggest nothing until there are several hours of use.
  - Never apply a suggestion without a click, and offer Undo.
  - Never suggest unlocking from further away than now.

## Suggested order

1. The new popover, with today's features only.
2. Limits by time.
3. Suggested limits.
