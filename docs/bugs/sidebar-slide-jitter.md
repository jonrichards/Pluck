# Sidebar slide: lagging editor and frozen title-bar divider

**Status:** Fixed in PR #4.
**Affected:** PR #4 (collapsible sidebar) rebased onto Pluck 1.1, on macOS 27.2 with Helix Native 3.82 and Helix Stadium Native 1.5.

## Symptoms

1. **The editor lags the sidebar slide.** After clicking the sidebar button, the plugin kept resizing for more than 600 ms with Helix Native and more than 800 ms with Stadium, well past the 0.2 s slide. Stadium jittered and was sometimes stuck short of full width. Dragging the window edge looked fine.
2. **The divider's title-bar segment lags.** The part of the sidebar divider under the title bar, and the sidebar background there, stayed put during the slide and then jumped into place.

Neither happened in PR #4 before the rebase, which was based on Pluck 1.0.

## Investigation

### The frozen title-bar segment

A test build with a 3 s slide let screenshots catch it mid-slide: the title-bar part of the sidebar stood still while the sidebar below it moved. Each suspect was removed in its own slow-motion build:

| Removed | Title-bar segment |
| --- | --- |
| 1.1's plugin picker in the title bar | Frozen |
| `navigationTitle` | Frozen |
| Picker and `navigationTitle` together | Frozen |
| 1.1's Plugin menu | Frozen |
| The editor's scroll view (replaced by a plain clipping view, or 1.0's editor host) | Frozen |
| Out-of-process loading | Frozen |
| Editor `.clipped()`, sidebar `.fixedSize` and `.layoutPriority` | Frozen |
| Editor `minWidth` frame | Frozen |
| Editor `minWidth` frame **and** editor `.clipped()` | **Moves with the sidebar** |

**Cause:** 1.1's `minWidth` frame together with `.clipped()` on the editor view. Removing either one alone isn't enough.

**Fix:** remove both. They're redundant here: the window's minimum width already guarantees the editor's minimum, and the scroll view clips the plugin view.

### The lagging editor

Host-side logging counted how often the plugin view was resized per slide:

| Build | Resizes per slide | Notes |
| --- | --- | --- |
| PR #4 before the rebase (in-process) | 6–9 | Each resize rendered in the same pass as Pluck's layout |
| PR #4 after the rebase (out of process) | 24 | Same 0.2 s geometry; the plugin renders behind |

The editor's geometry settled within about 210 ms in every build. The lag was in the plugin's rendering: out of process, the editor is an `NSRemoteView` drawn by another process, and it falls behind when it gets a new size on every frame. Building the variants in [Plugin loading](../plugin-loading.md) and comparing them by eye confirmed this: switching only the loading mode turned the smooth build into a jittery one and the other way round.

Changes that were tried and not kept:

- **Resize at most 30 times a second:** cured the trailing redraws, but the editor's width stepped visibly during the slide.
- **Resize once per slide:** no live reflow.
- **Remote-view animation sync and live-resize hooks:** the editor resized smoothly but the slide itself slowed down.

**Fix:** load plugins in-process, one plugin per process, and relaunch Pluck to switch plugins. See [Plugin loading](../plugin-loading.md).

## Lessons

- Out-of-process AU editors are remote views. Any animated layout change that resizes them will lag; a live window resize won't.
- Slowing an animation down (3 s instead of 0.2 s) is an effective way to see per-frame rendering problems in screenshots.
