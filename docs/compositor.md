# Compositor notes

What it takes to bend a live macOS window. Everything here was seen on macOS 15.8.3 (24H241), Apple silicon, with SIP on. These are private calls and may change with any update.

## One frame

1. The window's display link fires. The app takes the latest drag position and steps the springs, about 1/120 s at a time.
2. The 5 × 5 spring grid is refined to 17 × 17. If a cell would fold, the curves are straightened for that frame.
3. One SkyLight transaction carries the window's new position and its mesh: `SLSTransactionMoveWindowWithGroup` and `SLSTransactionSetWindowWarp`.
4. When the window settles, the mesh is cleared.

Each app runs its own springs and bends its own window. When the windows touch, they swap positions over pipes without waiting for each other. Each one works out its own pressure from the overlap.

## Move and mesh belong together

WindowServer carries a mesh along when the window moves, and AppKit sends its own move at the end of the run loop turn. A mesh made for the new position but sent before that move ends up one whole step too far.

| Sequence | Hit area afterwards |
| --- | --- |
| Warp, then `setFrameTopLeftPoint` by 100 points | Moves by 100 points with the window |
| `setFrameTopLeftPoint` by 40 points, then a direct warp | 40 points too far on every step, once AppKit's move arrives |
| `setFrameTopLeftPoint`, then one transaction with move and warp | Correct before and after AppKit's move |

During a drag only SkyLight moves the window. AppKit hears about the new position after the release, or when the window reaches another display. With both moving it, AppKit's request sometimes arrived late and pulled the window back a step.

Committing with flag 0 took a median of 0.03 ms. Flag 1 took 0.11 ms, with a 95th percentile of 3.5 ms, so the drag uses flag 0.

## Mesh format and cost

`SLSSetWindowWarp` reads four 32-bit floats per vertex: local x and y, then screen x and y, in points from the top left of the main display. Rows run left to right.

Each cell is drawn separately, and neighbors only line up while they stay close to parallelograms. A strongly bent 5 × 5 grid shows tears. A finer grid hides them but costs WindowServer more, here at 120 updates a second:

| Grid | WindowServer, share of one core |
| --- | --- |
| Idle | about 33% |
| 17 × 17 | 42% |
| 33 × 33 | 81% |
| 65 × 65 | 110% |

The window's shadow bends with the mesh and adds 1 to 3%.

## Only the owner can bend a window

Blancmange could not bend the white window from outside. The white app could bend that same window itself. That is why each app applies its own mesh.

Disassembling SkyLight shows a likely reason. `SLSSetWindowWarp` and its transaction version both ask whether the caller holds `kCGSWindowRightPresenter` on the window, and skip the mesh if not. Two consequences:

- Both calls can return 0 when nothing happened, so 0 proves nothing.
- The warp path turns off the check for screen capture access, so granting Screen Recording should not help.

This comes from reading the code, not from tracing WindowServer while it runs.

| Stage | What the code does |
| --- | --- |
| `SLSSetWindowWarp` | Can return 0 after an empty window lookup, and returns 0 after sending |
| `__XSetWindowWarp` | Calls `connection_holds_rights_on_window` and skips the mesh on failure |
| `PKGTransactionSetWindowWarp` | Asks the same question through `_PKGTransactionCheckWindowAccess` |
| `CGXWindow::set_mesh_warp` | Reached by both. Stores the mesh and schedules a redraw |

SkyLight also exports calls that grant window rights. Blancmange does not use them, and whether an ordinary app could is untested.

## Experiments

Keep both windows uncovered and leave the mouse alone while these run. The desktop needs to be at least 1,040 points wide. Results go to `.build/<command>.log`.

| Command | What it checks |
| --- | --- |
| `make probe` | Each app bends its own window. Passes if the clickable area follows a known 64-point shift and comes back. |
| `make compare` | Blancmange tries to bend both windows, first with direct calls and then with transactions. |
| `make investigate` | Blancmange tries the white window, then the white app tries the same one. |
| `make relay` | The white window sends its moves to Blancmange and gets meshes back over a pipe, as in the first version. |
| `make transaction` | The normal windows, with transactions also for the calls that do not move anything. |

In `make investigate`, the controller left the white window unchanged and the owner shifted it, with both calls. The controller had no presenter right on that window and the owner did.

These tests ask macOS which window is under a point, using `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`. They measure the clickable area, not the pixels. With **F** on, the white window's caption reads **Owner** when it runs its own springs, **Relay** when it uses the pipe and **Target** when it is being bent from outside.

### Checking clicks

1. Click the middle of a window and wait for it to settle. The Terminal prints local and screen offsets, both near 0.
2. Press **H**. A ring appears. Click it where you see it, within 12 seconds.
3. If local is near (0, 0) and screen near (+64, 0), AppKit mapped the click back to the unbent window. If both read (+64, 0), it did not.

## Other apps

Finder and Safari offer no way in. Their scripting dictionaries, Finder Sync, Safari extensions and Accessibility expose a position and a rectangle at most, never a mesh. Bending them from outside would run into the same ownership check.

Tools that wobble every window animate a captured picture in an overlay, such as [macompiz](https://github.com/meneerkrabs/macompiz#system-wide-wobble-no-sip--experimental) and [Wobbly](https://github.com/jsgrrchg/Wobbly#how-it-works). `make finder` tries that with a single Finder window. Its two timings are separate, so do not add them: **Move** runs from a drag event to the warp call, and **Frame** from a source frame's timestamp to its preview.

## Switching desktops

Two leads from disassembly, neither tried:

- Dock calls `SLSTransactionSetSpaceTransform` in 26 places. The transform is affine, so it can slide, scale or shear a Space but not bend it.
- SkyLight has a built-in cube transition, `TransitionCubeMetal`, that appears to work from snapshots.

[Spacewalk](https://github.com/InsaneArts/Spacewalk) takes another route, with snapshots over a real switch.

## Input

macOS gives trackpad touches only to the active app's window, and these windows belong to two apps. So both read the fingers through the private MultitouchSupport framework, which needed no permission here. Without it, AppKit's touches still work in the active window. A third finger lets go, which leaves system gestures alone.

## Related reading

- [Jello's spring model](https://iamdeco.de/projects/wobbly-windows/)
- [An early window warp sample](https://github.com/sailesha/CGSSetWindowWarp-Sample/blob/master/windowAnimation.mm)
- [The Dock's mesh](https://www.raphaelsalaja.com/work/genie)
