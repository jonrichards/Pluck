# Plugin editor minimum sizes

**Status:** Merged in PR #4. Every number and rule here is open to change.

## Context

Helix Native and Helix Stadium Native place their header controls differently, so each needs its own minimum editor size before controls start to disappear. Stadium 1.5 also added a built-in sidebar of its own, which Pluck has to work alongside its own collapsible sidebar.

Pluck 1.1 hosts the editor in a scroll view whose content never gets smaller than the plugin's `preferredContentSize`. Neither plugin reports a preferred size (both return `{0, 0}`), so 1.1 falls back to each view's default frame: 1034 × 656 for Helix Native and 1280 × 720 for Stadium. Those are default sizes, not minimums. In a smaller window the editor stays at its default size and its right and bottom edges are clipped, including Stadium's resize corner.

## Where Logic's minimums come from

The plugins don't declare a minimum size anywhere that Pluck could read:

- Neither bundle's `Info.plist` or resources contains size information. AUv2 has no standard minimum-size property either.
- Loaded in-process the way Logic Pro loads them, neither editor sets a minimum size or a delegate on its host window. Both editors accept any frame the host gives them; I tested down to 400 × 300.
- Both plugins draw their own resize corner, and the view binaries contain live-resize handling. The minimums you see in Logic are therefore most likely limits inside Line 6's resize-corner code, not choices made by Logic. Pluck has to supply its own minimums.

## Measured references

Editor area only, in points. Logic's header (102 pt) and footer (40 pt) are excluded. The Logic sizes come from screenshots and are accurate to about ±1%.

| Plugin | Situation | Editor size |
| --- | --- | --- |
| Helix Native 3.82 | Logic Pro's smallest window | ≈ 954 × 425 |
| Helix Stadium Native 1.5 | Logic Pro's smallest window, Stadium sidebar closed | ≈ 990 × 602 |
| Helix Stadium Native 1.5 | Logic Pro's smallest window, Stadium sidebar open | ≈ 1278 × 605 |
| Helix Stadium Native 1.5 | Breakpoint where its block browser shows, with three amp knobs beside the default-width amp list | 853 × 600 |

## Proposed rules

1. **Each plugin has its own minimum editor size.**
   - Helix Native: **954 × 425**, matching Logic, so all of its header buttons stay visible.
   - Helix Stadium Native: **853 × 600**. This is Stadium's own layout breakpoint, narrower than Logic's 990 pt but still a complete layout. When Stadium opens at 852 pt or narrower, it hides its block browser. During a live resize it keeps the browser down to about 842 pt, so the minimum uses the stricter value: the layout is the same however the window reached its size.
2. **Pluck's sidebar adds to the window's minimum width and never takes room from the editor.**
   - Sidebar shown: window minimum width = editor minimum + 291 pt (290 pt sidebar plus a 1 pt divider).
   - Sidebar hidden: window minimum width = editor minimum.
   - Minimum height is the editor's minimum either way. The sidebar scrolls when it doesn't fit, and PANIC stays pinned below it.
3. **Stadium's built-in sidebar doesn't change any of this.** When Stadium opens its sidebar, Logic widens the plugin window to about 1278 pt. Pluck shouldn't: together with Pluck's own sidebar the window would be over 1560 pt wide and could run off a laptop screen, hiding Stadium's resize corner. Stadium squeezes its layout to fit instead, which is a better outcome than an unreachable resize corner.
4. **The scroll view stays as a safety net.** Its content stays at least the minimum configured for the current plugin, so when the visible area is smaller than that, the editor scrolls instead of being clipped. Pluck doesn't discover a plugin's real minimum: if a new plugin version needs more room, these numbers have to be measured again. The scroll view sizes its content in its own layout pass (`tile()`), in step with the window, rather than through a frame-change notification.
5. **The minimum is enforced once, on the window.** The editor view itself carries no `minWidth` frame and no `.clipped()`: the window's minimum width already guarantees the editor's, and the scroll view clips the plugin. With both modifiers on the editor, the title-bar part of Pluck's sidebar and divider stopped animating during the sidebar slide (see [the sidebar slide bug](bugs/sidebar-slide-jitter.md)).
6. **If no supported plugin is installed,** the placeholder uses the smallest minimum in each direction (853 × 425).
7. **Auto-fit applies to a first launch only.** When macOS has no saved frame for Pluck's window, the window is fitted once to the plugin's default size plus the sidebar, clamped to the screen but never below the minimum. The fit runs when the editor has loaded and is in a window, whichever comes last, and measures the area below the title bar. Its height floor is the plugin's minimum height instead of a fixed 680 pt.
8. **A restored window keeps its size.** That includes a plugin switch, which relaunches Pluck and restores the window: the size the user left is not reset to the plugin's default.
9. **A window that shows less than the minimum grows by the shortfall,** outside a live resize and full screen, staying within the screen. It never shrinks or moves a window it cannot grow, and tries once per geometry: if the screen has no room, the editor scrolls, and nothing is tried again until the window, the visible area, the minimum or the screen changes. See [the height overflow bug](bugs/stadium-height-overflow.md).

Plugins load in-process, one plugin per Pluck process; see [Plugin loading](plugin-loading.md).

## Open questions

- Should the Helix Native height minimum be raised to keep Pluck's sidebar from scrolling? At 425 pt, the sidebar scrolls.
- Should Pluck remember a window size per plugin, so switching between plugins doesn't keep resizing the window?
