# Stadium sometimes loads taller than the window

**Status:** Mitigated in PR #4. The cause isn't fully understood. The mitigation has been seen growing the window, and its final, one-step form is awaiting another occurrence.
**Affected:** Helix Stadium Native 1.5 in PR #4, on macOS 27.2.

## Symptom

Now and then Stadium loads with its editor taller than Pluck's window. Its bottom edge is cut off (the amp knobs' labels, for example), and the editor's scroll view shows a vertical scroller. While it's in this state, hovering the plugin's header also shows a highlight over the lower half of the header.

In the stuck state the editor is taller than the area below the title bar. SwiftUI centres it, so part of it extends up under the title bar and the rest falls off the bottom of the window. AppKit insets the part under the title bar (scroll views there are inset by their overlap with it), so the plugin's header stays visible and its bottom is what's cut off. The header highlight is probably the title bar's effect over that inset strip.

Two occurrences logged by the mitigation, with the window's frame in points:

| Plugin | Window height | Area below title bar | Inset | Editor's visible height | Minimum |
| --- | --- | --- | --- | --- | --- |
| Helix Native | 440 | 400 | 12.5 | 412.5 | 425 |
| Helix Stadium Native | 600 | 560 | 20 | 580 | 600 |

The inset is half the shortfall in both cases, which fits the centring.

## What we found

- **When it happens:** after switching from Helix Native to Stadium with a window shorter than Stadium needs. Native's minimum editor height is 425 pt, so the window can legitimately be that short. Switching relaunches Pluck, and macOS restores the window at its old size.
- **How it fails:** in the failing case, the restored window ended up 600 pt tall overall, leaving 560 pt below the 40 pt title bar for Stadium's 600 pt minimum editor. The 40 pt shortfall is exactly the title bar's height, which suggests the 600 pt minimum was briefly applied to the whole window, title bar included, but that isn't confirmed.
- **How often:** reproduced once in five tries of the same sequence, and seen once more in normal use. The other tries restored a 640 pt window, which fits.
- **What isn't the cause:**
  - Launching straight into Stadium with a short saved window comes up correctly at 640 pt.
  - Dragging the window can't go below 640 pt with Stadium loaded.
  - Setting the window's frame directly to 600 pt is corrected back to 640 pt by SwiftUI.

  Only macOS's window restoration after a relaunch produced the bad size.
- **Auto-fit doesn't step in:** 1.1 resized the window to the plugin's default size whenever the editor loaded. In PR #4 that never happened, because the editor finished loading before it was in a window, so the auto-fit returned early. Auto-fit now waits for the window, but applies to a first launch only, so a restored window still relies on the mitigation below.

## Mitigation

Whenever the area below the title bar is smaller than the plugin's minimum editor size, outside a live resize, the editor's scroll view grows the window by the shortfall. It waits 0.3 s so layout and the sidebar slide settle first, keeps the title bar where it is, and stays within the screen. This doesn't depend on winning the restore race. It is skipped in full screen, never shrinks or moves a window it cannot grow, and tries once per geometry: when the screen has no room the editor scrolls, and nothing is tried again until the window, the visible area, the minimum or the screen changes.

It took three tries to get right:

1. The first restarted its 0.3 s wait on every layout pass. With Stadium loaded, the editor lays out about every 0.1 s even when idle (Stadium's own animations), so the wait never finished. It now fires 0.3 s after the shortfall is first seen, without restarting, and measures the shortfall again when it does.
2. Both measured the scroll view's clip view, which includes the title-bar inset, so they saw no shortfall. The third version measured the visible area net of the insets. That caught both occurrences above, but grew the window only by the inset, half the shortfall.
3. The growth is now measured against the area below the title bar (the window's `contentLayoutRect`), which gives the whole shortfall in one step.

## Open questions

- Why does the restore sometimes settle at the minimum height for the whole window rather than for the area below the title bar?
- Should a restored window ever be refitted? Auto-fit now runs on a first launch only, because fitting on every launch, and so on every plugin switch, would override the size the user last left the window at (see rules 7 and 8 in [Plugin editor minimum sizes](../plugin-editor-sizing.md)).
- The mitigation's geometry and scheduling are unit-tested with the two occurrences above, but the restore race itself has not been reproduced in a test, and full-screen behaviour has not been checked with a real editor.
