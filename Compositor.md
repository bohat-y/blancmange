# Compositor findings

## Why both submission paths can leave Blancmange White flat

On macOS 15.8.3 (24H241, Apple silicon), the direct and transaction handlers both ask about the presenter right before calling the same mesh implementation. The installed SkyLight framework identifies this right as `kCGSWindowRightPresenter`. Switching between the two APIs changes how the mesh travels to the compositor. The tested application connections showed the same behavior on both paths.

The earlier desktop comparison showed a shift only on the controller's own window. That is consistent with the presenter check. A zero submission status does not establish that the check ran, that it passed, or that pixels changed. The evidence does not establish that SIP caused the outcome.

## Local evidence

I used `otool -L` on WindowServer and `dyld_info -disassemble` on the installed arm64e SkyLight framework. The following symbols are from this OS build. They may change with macOS updates.

| Stage | Observation |
| --- | --- |
| Client lookup | `CGSWindowGetMappedImpl` checks a local table. When requested it can also ask the server about a missing entry and construct a local representation. Absence from the initial table alone does not establish failure. |
| Direct submission | `SLSSetWindowWarp` can exit with zero after an empty lookup. Its message submission path also returns zero without an application-level acknowledgement. |
| Direct handling | `__XSetWindowWarp` looks up the window and connection, calls `connection_holds_rights_on_window`, and skips the mesh setter if the check fails. |
| Transaction handling | `PKGTransactionSetWindowWarp` decodes the grid and calls `_PKGTransactionCheckWindowAccess`. This helper consults the same rights function. If no window is returned, the mesh setter is skipped. |
| Right name | Both call sites request mask 4. A local read-only call to `SLSWindowRightKeyForMask(4)` returned `kCGSWindowRightPresenter`. |
| Geometry | Both handlers call `CGXWindow::set_mesh_warp`. Its implementation initializes mesh cells, invalidates the display geometry and schedules a display update. |

These observations come from static inspection and a key lookup. They do not constitute a trace of a live WindowServer process.

## Does Screen Recording change the transaction result?

The shared helper has a conditional screen capture check, but the **warp caller disables that branch** on this build. At the call to `_PKGTransactionCheckWindowAccess`, `PKGTransactionSetWindowWarp` supplies 4 in `w2`, 17 in `w3` and zero in `w4`. The helper saves the fifth argument in `x21`. After a failed rights check, it tests bit zero of `w21`, which is clear. It returns a null window before reaching the capture check. The nonzero fourth argument is distinct from this flag.

The field discussed in the independent analysis is window sharing state. `WSGetSharedWindowState` reads it and `WSWindowInternalSetSharedState` writes it. The installed Core Graphics header names value 2 `kCGWindowSharingReadWrite`. This is a sharing mode, not a class of application window. The conditional check in this helper does not establish a reason to grant Screen Recording for the warp test.

The framework also exports private window-right grant functions. Their presence alone does not establish a supported delegation contract or its availability to ordinary apps. Blancmange neither requests nor transfers these rights.

## How to interpret the experiment

The existing comparison varied both ownership and the window being deformed. The new control holds the white window, its position, the mesh, the API and the observer constant within each run. The controller requests the shift first. After clearing and rechecking the baseline, the target reconstructs the same mesh from its own frame and applies it with its own connection. A moved window cancels the control. The target schedules its own clear and attempts cleanup on termination.

The log reports the three returned masks from `SLSConnectionGetHeldWindowRights` as raw values. In this build the first two derive from two forms of a per-connection test. The second excludes bits already set in the first. The third is derived from the window sharing state. The diagnostic reports the presenter bit separately for the first two and leaves errors as unknown. These are private interfaces, so the readout is supporting evidence, not a complete authorization decision.

| Controller on white | Owner on white | Interpretation if both clears restore baseline |
| --- | --- | --- |
| Unchanged | Shifted | Same-window evidence of a connection-dependent effect. Compare the presenter fields. |
| Shifted | Shifted | Both paths moved the hit area on this run. Check the visible ring and actual clicks. |
| Unchanged | Unchanged | Owner control also failed to move the hit area. Check visible motion, occlusion and timing. |
| Shifted | Unchanged | Unexpected asymmetry. Check owner submission, timing and the visible ring. |

## Measured result and cooperative implementation

The desktop `make investigate` run on macOS 15.8.3 returned `controller=unchanged owner=shifted restored=true` for both APIs. For the same white window, the controller had no presenter bit in either connection mask. The owner had it in the additional mask. This supports a connection-dependent effect. The owner calibration deliberately held a single deformation for two seconds.

The cooperative experiment (`make relay` and `make probe`) extends the owner result to continuous motion. Blancmange sends a stream of window-relative meshes to the cooperating Blancmange White process. Blancmange White gets the destination window ID only from its own AppKit window. It adds the latest window origin to the destinations so an intervening drag event does not pull the pin back to an old cursor position. The original comparison and investigation runs keep this stream disabled.

The original desktop demo reported 60 redraws per second for both windows. Weighting each interval by its sampled move count gives approximately 3.6 ms from move to submission for black (41 moves) and 5.8 ms for white (43 moves). These timings exclude display presentation. The default interactive modes now run identical local drivers inside each owner, removing both pipe trips from white's drag path. Compare `make demo` with `make relay` to measure the difference on a desktop.

The cooperative direct-mode desktop probe passed for both apps. The white window reported 165 motion submissions with 94.1 points of peak requested displacement, then a separate 64-point calibration. Its sampled hit area shifted during calibration and returned to baseline on clear. Subsequent interactive logs also show multi-frame drags and normal release checks. Frame counts measure submissions, not displayed frames.

No window permissions are granted or transferred. This approach requires the other app to participate. It cannot establish that an arbitrary application will allow an external warp.

## What this means for an effects engine

The existing solver and native warp are useful for surfaces Blancmange owns. For other applications, [macompiz's system-wide wobble notes](https://github.com/meneerkrabs/macompiz#system-wide-wobble-no-sip--experimental) describe a live window capture animated in a separate overlay. [Kinetiq's setup](https://github.com/Invernomut0/Kinetiq#readme) also calls out window capture and Accessibility for window movement. Neither is evidence that an ordinary controller can warp a different app's live surface through these two calls.

## Moving and warping together

These hit tests on macOS 15.8.3 used a window owned by the test process.

| Sequence | Hit area afterwards |
| --- | --- |
| Warp, then `setFrameTopLeftPoint` by 100 points | Shifted by 100 points once AppKit sent the move. The mesh travels with the window. |
| `setFrameTopLeftPoint` by 40 points, then a direct warp for the new position | Correct until AppKit sent the move, then 40 points too far. Repeated on every step. |
| `setFrameTopLeftPoint`, then one transaction with the move and the warp | Correct before and after AppKit's own move. |

A transaction move alone leaves `NSWindow.frame` at its old value, so the app still tells AppKit about every move. Committing with flag 0 took a median of 0.03 ms and flag 1 took 0.11 ms with a 95th percentile of 3.5 ms. The drag path uses flag 0.

The compositor draws each mesh cell separately. Neighboring cells only line up while they stay close to parallelograms, so a strongly bent 5 × 5 grid shows tears. In one test at 120 submissions per second, WindowServer used about 42 percent of a core with a 17 × 17 grid, 81 with 33 × 33 and 110 with 65 × 65. Idle was about 33.

## Can Finder and Safari participate?

With SIP enabled on 15.8.3, I found no interface in the installed scripting dictionaries or documented extension APIs that lets Blancmange supply a mesh to either app or ask it to delegate presentation. These were read-only interface checks. The measured warp and hit tests above used Blancmange White, not Finder or Safari.

| Interface checked | What it exposes |
| --- | --- |
| Finder 15.5 | The `window` class in `Finder.sdef` has position and rectangular bounds. [Finder Sync](https://developer.apple.com/library/archive/documentation/General/Conceptual/ExtensibilityPG/Finder.html) runs separately and provides badges, menus and toolbar integration. |
| Safari 27.2 | `sdef /Applications/Safari.app` imports the rectangular window bounds from `CocoaStandard.sdef` and adds tab access. The [SFSafariWindow proxy](https://developer.apple.com/documentation/safariservices/sfsafariwindow) exposes tabs, a toolbar item and close. It provides no access to the browser's rendering surface. |
| Accessibility | The macOS 15.1 SDK's `AXAttributeConstants.h` defines position and size. Even when writable, resizing changes the rectangle and can cause the app to lay out its content again. It cannot pull one corner independently. |

The white window works because its owner applies each mesh. A grant would also need a willing participant. [Jello](https://github.com/iamDecode/Jello#usage) specifically reports problems with Finder. [Wobbly](https://github.com/jsgrrchg/Wobbly#how-it-works) uses a captured image for its system-wide effect.

### Latency decision

The separate `make finder` experiment keeps capture out of the drag path. It presents a labeled live copy, leaving the original visible. It can exercise the last two timings below. It does not attempt a handoff between the original and the copy.

* **Drag start** covers the handoff from the real window to the first usable image.
* **Pointer response** measures how closely the grabbed vertex follows the cursor. The other vertices deliberately trail it. The solver could follow the cursor independently of image arrival.
* **Content freshness** measures how far a live page or video trails the original. A frozen snapshot removes repeated capture work but freezes that content for the entire drag.

[Apple's ScreenCaptureKit presentation](https://developer.apple.com/videos/play/wwdc2022/10155/) describes a pool of surfaces. Its depth alone gives no fixed frame delay. [macompiz](https://github.com/meneerkrabs/macompiz#system-wide-wobble-no-sip--experimental) reports some delay on fast flicks. There is no local capture timing measurement. A 120 Hz physics loop alone says nothing about when a captured frame appears.

Revisit native integration if an app exposes a way to apply a mesh or delegate presentation. The first acceptance test would be the existing 64-point calibration on a live window, checking visible motion, actual clicks and restoration before attempting continuous drag.

## What about desktop switching?

Static inspection on macOS 15.8.3 (24H241) points to two distinct mechanisms.

* **Space transforms.** The installed Dock executable has 26 calls to `SLSTransactionSetSpaceTransform` in its disassembly. SkyLight's `SLSSpaceGetTransform` reads an affine transform. Affine geometry can express a slide, scale or shear. A flexible mesh or perspective cube would need more. These call sites do not identify which animations use them or establish that a normal app can transform a managed Space.
* **Native transition effects.** SkyLight's `new_transition` references the `TransitionCubeMetal` vtable. Its style method returns 7. Both `CGXMarkTransitionStart` and `CGXMarkTransitionEnd` call `Transition::PopulateCapture`. The cube's `DrawFrom` and `DrawTo` call a renderer taking a snapshot index. This is evidence for an internal snapshot transition. Whether an app can coordinate it with a real Space change remains untested.

The public [Space change notification](https://developer.apple.com/documentation/appkit/nsworkspace/activespacedidchangenotification) carries no progress information. [Spacewalk](https://github.com/InsaneArts/Spacewalk) documents a separate approach using snapshots over a real switch and targets macOS 26.6 or later. A good test on Sequoia would first verify the native cube between two states of a single owned window. Desktop switching would then need its own test for the destination Space, focus, cancellation and any extra system slide. No Space settings or transforms were changed during inspection.
