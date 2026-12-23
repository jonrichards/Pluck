# Plugin loading: in-process, one plugin per process

**Status:** Proposed in PR #4, pending the maintainer's review.

## Context

Pluck 1.1 loads Helix Native and Helix Stadium Native out of process (`AVAudioUnit.instantiate(with:options: .loadOutOfProcess)`). That isolates the two plugins from each other, which matters: loaded into one process, they collide on 23 Objective-C classes, including their core view classes (`XGView`, `XGLayer`) and their dialog windows. The runtime keeps only one implementation of each class, so a plugin loaded second can end up running the first plugin's code. Out-of-process loading also keeps a plugin crash from taking Pluck down with it.

Out of process, though, the plugin's editor is an `NSRemoteView`: a view rendered by a separate system process. AppKit keeps a remote view in step with the host during a live window resize, so dragging the window edge looks fine. It doesn't during an animated layout change such as Pluck's 0.2 s sidebar slide. The editor gets about 24 sizes during the slide and renders them behind the host, so it keeps resizing for 0.6 s (Helix Native) to 0.8 s (Stadium) after the slide ends, jitters, and is sometimes stuck short of full width. See [the sidebar slide bug](bugs/sidebar-slide-jitter.md).

## What we tested

Each variant ran on macOS 27.2 with Helix Native 3.82 and Helix Stadium Native 1.5. Plugin resize counts are per 0.2 s sidebar slide, measured from the host side; the verdicts on smoothness are by eye.

| Variant | Loading | Editor sizing | Result |
| --- | --- | --- | --- |
| 1.0-based build (PR #4 before the rebase) | In-process | Plugin view pinned to the container | Smooth. 6–9 resizes per slide, each rendered in the same pass as Pluck's layout. |
| 1.1-based build (PR #4 rebased) | Out of process | Scroll view, frame-change notification | Slow and jittery: 24 resizes per slide, 0.6–0.8 s of trailing redraws. |
| A: 1.0-based build with out-of-process loading switched on | Out of process | Plugin view pinned to the container | Broken: the remote view holds its own size, so the sidebar overflows the window and the editor doesn't fill it when the sidebar is hidden. This is presumably why 1.1 wraps the editor in a scroll view. |
| B: 1.1-based build with in-process loading switched on | In-process | Scroll view, sized in `tile()` | Smooth; the best of the variants. |
| C: 1.1-based build, live-resize hooks around the slide | Out of process | Scroll view, plus `viewWillStartLiveResize`/`viewDidEndLiveResize` on the remote view | Editor resizes smoothly, but the sidebar slide itself becomes slow. |
| D: 1.1-based build, remote view animation sync | Out of process | Scroll view, plus `NSRemoteView.synchronizesImplicitAnimations` (private) | Same as C. Also, now and then Stadium loaded taller than the window when switching to it with the sidebar hidden. |
| N: 1.1-based build as it stood | Out of process | Scroll view, sized in `tile()` | Jitters; Stadium is sometimes stuck short of full width after the slide. |
| Resize limit | Out of process | At most 30 resizes per second (7–8 per slide) | Fixed the trailing redraws, but the editor's width visibly stepped during the slide. |
| Resize once per slide | Out of process | Final width at the start when widening, at the end when narrowing | Rejected: no live reflow, so it isn't the smooth resize the 1.0-based build had. |
| R: in-process, relaunch on switch | In-process | Scroll view, sized in `tile()` | Smooth, like B. Switching plugins relaunches Pluck. |

## Decision

1. **Load plugins in-process,** so the editor resizes in the same pass as Pluck's layout.
2. **Load only one Line 6 plugin per Pluck process.** A process is reserved for the first plugin it attempts to load (`PluginProcessGuard`, exposed as `AudioEngineManager.pluginReservedForProcess`), even when that load fails, and the guard refuses to instantiate any other. Classes from a loaded bundle can't be unloaded, so there is no way to flush the first plugin's classes and load the other into the same process.
3. **Switching to the other plugin relaunches Pluck.** `selectPlugin(_:)` stops the engine, saves the current preset and the new selection, then calls `relaunchHandler`. The app delegate starts a helper shell (`AppRelauncher`) that waits for Pluck to exit and reopens it, so the two instances never run at once or compete for the audio devices. The helper waits at most 15 s and never signals Pluck; if Pluck is still running after that, the relaunch is abandoned and the previous selection is restored. The new instance loads the newly selected plugin. Without a handler, or when the relaunch can't be scheduled, the switch is refused and the previous selection is restored.

## Consequences

- **Switching takes about 2 s,** of which the relaunch is about 0.4 s. Measured from the click to the new plugin's preset being restored: 2.1 s from Stadium to Helix Native and 1.7 s back. Loading the plugin itself takes 1.4–1.7 s either way.
- **The window disappears briefly during a switch.** This is the most visible cost, and it's jarring, but it's the least bad option we found.
- **A plugin crash now takes Pluck down with it,** as it did before 1.1.
- **Within one session, plugins never share a process,** so the class collisions can't happen.

## Alternatives not chosen

- **Keep out-of-process loading** (1.1). Every attempt to keep a remote editor in step with an animated slide either jittered (N, the resize limit) or slowed the slide down (C, D).
- **In-process with in-place switching** (B). Smooth and simpler, and a quick switch test showed no visible problem, but it relies on undefined behavior once both plugins have been loaded.
- **Hybrid loading:** the first plugin of a session in-process, the other out of process. It avoids the relaunch, but the slide jitters again after a switch until the next launch, and it keeps both loading paths in the code.

## Open questions

- Could the relaunch keep a window on screen, for example by having the new instance open at the old window's frame before the old one closes?
