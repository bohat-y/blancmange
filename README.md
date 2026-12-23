# Blancmange

macOS windows made of jelly.

A Swift/AppKit experiment with two cooperating windows, local spring physics, Metal rendering and native SkyLight deformation.

![The two windows compress along their shared edge](JellyContact.png)

[Compare the old and new motion](JellyFlow.mp4) for the same drag one point below the top edge. The black panel uses the previous solver and the white panel uses the update in this offline comparison. Both windows use the updated solver in the app. The [earlier collision preview](JellyContact.mp4) shows the original contact experiment. Run `make collide` for the current desktop version.

Watch the [black window](JellyPreview.mp4) and [white window](JellyTargetPreview.mp4) previews. Both are rendered offline. The white window preview uses the solver's mesh after serialization and decoding. Neither preview is a WindowServer recording.

## Run on a Mac

From this directory in a logged-in desktop Terminal with Xcode and its Metal compiler installed, run the following commands separately.

| Command | What it does |
| --- | --- |
| `make run` | Drag either window. Each app runs its own physics and applies its own mesh. |
| `make collide` | Press black into white, hold briefly, withdraw and leave both windows interactive. |
| `make demo` | Move both windows automatically once, then leave them open for manual drags. Click or press Esc to interrupt a window's motion. |
| `make pacing` | Run the demo with Metal presentation timing enabled, then drag either window. |
| `make meshbench` | Benchmark mesh interpolation and validation on the CPU and compare a synchronous Metal compute version when a GPU is available. |
| `make relay` | Repeat the demo with the earlier cross-process path for the white window. |
| `make finder` | Open the separate BlancmangeFinder demo and select a single Finder window for a live, draggable copy. Requires macOS 15.2 or newer. |
| `make debug` | Start both windows with the live mesh overlay enabled. |
| `make investigate` | Compare the controller and owner on the same white window, once per API. Allow about 18 seconds. |
| `make compare` | Test external submission without cooperation, first direct and then transactional. Allow about 12 seconds. |
| `make probe` | Print SIP status, run a six-second cooperative drag and hit test, and exit. |
| `make transaction` | Open both interactive windows using SkyLight transactions. |
| `make test` | Exercise physics, mesh packing, pipes and a simulated window backend without a display. |
| `make build` | Create and ad hoc sign `.build/Blancmange.app` and its bundled companion. |

The black window belongs to Blancmange. The white window belongs to Blancmange White, a separate app with its own PID and bundle identifier. Both owners draw continuously and move their own real frames. By default each app runs the same solver in its own process and applies the mesh with its own SkyLight connection. Each frame sends the window's new position and its mesh in one SkyLight transaction. The owner clears the warp after settling, on reset or at shutdown.

Press **F** for a caption along the bottom edge. The white window shows **Owner** there when it runs its own physics. **Relay** means the white window sends moves to Blancmange and receives meshes over a pipe. Both `make relay` and the cooperative `make probe` exercise that path. **Target** means the controller is testing external submission with `make compare`, `make investigate` or the `--external` executable flag. The two-window demo uses no global mouse monitor, screen capture, injection, or change to SIP.

Each owner announces its AppKit window number and PID at launch, before dragging and before calibration. The driver checks the PID against its own process or the child it launched. If Quartz has no entry yet (`quartz=unlisted`), the driver uses the direct AppKit announcement or the child's dedicated pipe. A conflicting PID blocks the warp. The latest Terminal output is saved in `.build/run.log` or `.build/probe.log`.

Drag either surface, flick it, and release. Look for lag at the far edge and continued movement of the lines. After the bounce, the frame should be rectangular at the drop location. **Esc** clears the selected warp. **Q** in Blancmange ends both apps. The × button closes the corresponding app.

## Test contact and rendering

Start with both windows floating side by side. Drag one partway into the other, pause, then pull away. Try a vertical approach too. **D** shows the physics grid. Contact activates while at least one window is being dragged. Both owners flatten the facing edges and allow the free sides to expand. On release the springs relax, even if the frames overlap. A tiled window and a default one meet along the edge they share. Deep overlap fades out the pressure so you can stack windows. A fast drag or a grab directly on the touching edge can still produce overlap.

* `Sources/Core/Contact.swift` computes pressure from the overlap of the two unwarped frames. `Sources/Shared/WindowPair.swift` exchanges changed positions, visibility and drag state over nonblocking pipes. Neither owner waits for a reply.
* `Sources/Core/WarpGrid.swift` interpolates the 5 × 5 control grid into a 17 × 17 native warp and checks that every cell remains convex. If a cell would fold, it straightens the curves for that frame. Calibration and the relay and external experiments keep their original 5 × 5 grids and run without contact.
* `Sources/Rendering/Cloth.metal` draws a slow cloth in bold lines that swell with the light. They are 16 points apart, because finer ones smear to gray in a compressed screen recording. The black window prints the lit side in white and the white window prints the shade in black. The folds are shaded on an 8-point grid, and only the lines are worked out per pixel. AppKit draws the controls, and SkyLight applies the warp to the entire window. The startup log identifies each renderer. A missing Metal device or pipeline falls back to AppKit. After building, run `.build/Blancmange.app/Contents/MacOS/Blancmange --cpu --collide` to compare with the fallback.

## Try a live Finder copy

1. Open a regular Finder window and run `make finder`. Select that window in the [macOS sharing picker](https://developer.apple.com/documentation/screencapturekit/sccontentsharingpicker). Cancel to quit. BlancmangeFinder checks the [selected windows](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/includedwindows) before starting.
2. Drag anywhere on **FINDER COPY**. The original stays in place. Buttons, files and folders inside the preview are pixels. Use the original for navigation.
3. Press **F** on the copy. Flick the copy to test movement. Place it next to Finder and scroll the original to test content updates. The preview keeps its initial size and fits new frames inside it.
4. Press **Q** or **Esc** with the copy focused to stop capture and quit. Closing the original can also end the stream.

**Move** averages the time from handling movement through submitting the warp. **Frame** averages the time from the source frame's [display timestamp](https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo/displaytime) through enqueueing it for preview. These timings run independently. Adding them would give a misleading number. Neither includes the final display refresh. A dash means there were no timed samples during the interval, which is common for static content.

BlancmangeFinder uses only the selected window's video. Frames stay in memory. Terminal output in `.build/finder.log` includes timing, geometry and diagnostic messages. No Accessibility permission or change to window managers is required.

## Use the trackpad

Point at either window and put two fingers on the trackpad. Spread them to stretch the window, pinch to squeeze it, turn them to twist it and slide them to shove it. The middle of your fingers stands for the pointer. The window resists more the further you go. A twist clicks every 5 degrees, like a dial, and you feel one firmer tap at the limit. Let go and it wobbles back. The window's real size never changes.

While dragging, press the trackpad harder to push a dent into the window around the pointer. This needs a Force Touch trackpad.

* `Sources/Core/Touch.swift` turns two fingers into a slide, a turn and a scale, and works out the shape to spring to. The limit keeps every grid cell convex.
* `Sources/Shared/Trackpad.swift` reads the fingers through the private MultitouchSupport framework. AppKit gives touches only to the active app's window, and the two windows belong to two apps. No permission was needed on the tested M4 Pro. Without the framework, AppKit's touches still work in the active window. Connect an external trackpad before starting.
* Pressure and the clicks use public AppKit calls. SkyLight still applies the warp.
* A third finger lets go, so three- and four-finger system gestures keep working.

## Tilt the laptop

Run `TILT=1 make run` on an Apple silicon MacBook. Each window slumps toward the low side as one soft block: the corners grip, the edges bow and the middle piles up downhill. It jiggles when the tilt changes. The windows treat the position about a second after launch as level.

* `Sources/Shared/TiltSource.swift` reads the built-in accelerometer and gyro through IOKit HID at 200 Hz. Both are undocumented. No root access was needed on the tested M4 Pro.
* `Sources/Core/GravityFilter.swift` combines them. The gyro follows rotation, so sliding the laptop sideways reads as far less tilt than it did with the accelerometer alone. If the gyro keeps contradicting the accelerometer, the filter drops it and says so in the Terminal.
* `JELLY_TILT_GAIN` sets the strength. The default is 10.
* `JELLY_TILT_BOUNCE` sets how long it jiggles, from 0 (syrup) to 1 (hardly stops). The default is 0.6.

## Close a window

The left button burns the window like a sheet of paper. `Sources/Rendering/Burn.metal` first works out when the fire reaches each point. Every frame compares that map with the clock, so the ragged edge, scorching, embers, flames, sparks and ash all follow the same fire. The window grows by a transparent margin to give the flames room.

`JELLY_BURN` sets the seconds the fire needs for a default-size window. The default is 2.2. Larger windows take a little longer.

## Check motion and frame pacing

Run `make pacing` and look in `.build/pacing.log` for **Metal presentation gaps**. Every 60 measured intervals, the log reports the median, 95th percentile and longest interval between Metal drawable presentations. A steady 120 Hz corresponds to about 8.33 ms. A steady 60 Hz corresponds to 16.67 ms. A much higher maximum can indicate a hitch, occlusion or a refresh rate change. Untimed counts callbacks with zero presentation time. These measurements cover the Metal layer. SkyLight does not report when its deformation appeared through the submission calls used here.

The regular paired windows take the latest drag position, integrate the springs and submit the move and the warp together in one display callback. During a drag only SkyLight moves the window. AppKit learns the new position after the release, or when the window reaches another display. If both move it, AppKit's request sometimes arrives after SkyLight's next one and pulls the window back a step. A held or tilted window that has come to rest keeps its warp without sending it again. A low-frequency timer handles cleanup when display callbacks stop. The separate relay and calibration experiments retain their timer clock.

`make meshbench` checks the compute shader against the CPU result on a repeatable 385-frame path before reporting GPU times. It measures the round trip to a validated CPU array because the native warp call takes a CPU pointer. Only this benchmark waits for Metal completion. The live path keeps geometry on the CPU.

## Read the live counters

Statistics start hidden. Press **F** to toggle them on either window. Each window updates its own counters about twice a second. Active samples go to Terminal even when hidden. Compare `.build/demo.log` and `.build/relay.log` after running the two demos separately. Keep the windows floating and away from screen edges during the comparison.

| Counter | Measurement |
| --- | --- |
| FPS | Metal frame submissions or fallback AppKit draws per second. The display link requests up to 120 Hz. On displays faster than 90 Hz the picture is drawn on every second refresh, while the window still moves and warps on every one. Actual presentation depends on the display and compositor. |
| Hz mesh | Owner warp submissions returning zero per second, including settling and calibration. This cannot confirm visible deformation. During external tests, the white window counts only its own submissions. |
| ms submit | Mean time from the latest handled drag event or scripted move to the return of its warp call. Frames without a new event are not counted. Includes waiting for the display callback, frame movement, solver scheduling and, in relay mode, both pipe trips. A dash means no new move was sampled. Event delivery before the move and time to display the pixels are outside this interval. |
| kB/s | Raw vertex bytes submitted per second in decimal kilobytes. The 17 × 17 grid carries 4,624 bytes per submission and the 5 × 5 grid carries 400. JSON framing, debug messages and pixel data are excluded. |

## See the physics

Press **D** in either window to toggle its overlay, including during a drag. Start with `make debug` or pass `--debug` to the Blancmange executable. [Watch the offline mesh preview](JellyDebug.mp4).

- The 25 dots and 40 lines show the solver's vertices and springs. The outer markers sit slightly inside the rounded corners for visibility.
- The ring marks the vertex pinned under the pointer. **Pin** counts from 1 at the upper left, going across each row. Release the mouse to unpin it.
- Larger halos indicate more requested displacement. **Max** is the largest requested offset from rest in screen points for the current frame.

The grid is drawn on the source surface. If WindowServer applies the warp, it bends with the window. Try **H** to request a known 64-point shift. A straight grid with **Max 64.0 pt** means you can see the request even if the display stays unchanged. During calibration the center ring is the click target.

## Test the private API

Use a desktop at least 1,040 points wide. Keep both windows uncovered. Run `make compare` and leave the mouse alone. Each owner moves its frame through the same path and releases. Next, a static calibration mesh requests a 64-point shift to the right for the middle row. White marks at the top and bottom show the original centerline. Watch whether the rings move right of the marks for two seconds and return to center.

The first pair is captioned Direct and the second Transaction. The controller still submits both warps in each run. Results go to `.build/compare.log`. An unconfirmed hit test produces a nonzero exit after both runs. The interactive transaction test writes `.build/transaction.log`.

The controller samples the frontmost window at three locations along the centerline with `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`. Each boolean means that point would hit the test window.

| Phase | 32 pt from left | Original center | 32 pt beyond right |
| --- | --- | --- | --- |
| After drag release and before calibration | true | true | false |
| If the hit region follows calibration | false | true | true |
| After clearing calibration | true | true | false |

The probe reports PASS per process only for this full sequence. In cooperative mode the white window must also report a multi-frame warp with nonzero displacement. The `owner frames` log line counts successful submissions and reports peak requested displacement. An unchanged hit region with a visible warp means drawing and input diverge. Unchanged hits alone cannot distinguish that case from an ignored warp. A successful result here covers these two apps only. Check actual event coordinates separately.

1. In `make run`, click the middle of a window, release, and wait for settling. Inspect the terminal's local and screen offsets. Both should be near zero.
2. Press **H**. Look for “Probe sent” followed by the edge check. A ring appears in the middle. Click it wherever it shows within 12 seconds. The controller prints both offsets relative to the original center and clears the mesh. If AppKit maps the click back to the source, local should be near (0, 0) while screen is near (+64, 0). If both read near (+64, 0), local coordinates followed the physical pointer.
3. Click the middle again. Both offsets should again be near zero. Repeat on the other window. Escape cancels calibration.

## Implementation notes

- The solver divides each display interval into spring steps close to 1/120 s, limiting catch-up to eight steps. Neighboring vertices share velocity through damping. A nonuniform 5 × 5 grid places one vertex at the press. Local strain limits keep narrow cells from flattening the entire mesh. On release the former pin joins the other springs. Pressing a window that is still moving carries its shape and momentum onto the new grid. The owner clears the warp after settling.
- WindowServer moves a mesh along with its window, and AppKit sends its own move at the end of the run loop turn. A warp for the new position sent before that move ends up one whole move too far. On macOS 15.8.3, with 40-point steps, `SLSSetWindowWarp` after `setFrameTopLeftPoint` left the hit area 40 points ahead on every frame. Putting `SLSTransactionMoveWindowWithGroup` and `SLSTransactionSetWindowWarp` in one transaction left it exactly in place. AppKit still gets the same move, so `NSWindow.frame` stays correct.
- WindowServer bends the window shadow with the mesh. Keeping it on added 1 to 3 percent of a core in WindowServer for one window at 120 submissions per second.
- Examining the installed arm64 SkyLight on macOS 15.8.3 (24H241) showed that `SLSSetWindowWarp` reads four single-precision floats per vertex. A 5 × 5 mesh occupies 400 bytes. Each row runs left to right with local x/y and global Quartz x/y in points. The origin is at the top left of the primary display.
- The local disassembly includes a path returning zero without sending the warp and a path that returns zero after the Mach message. A zero result alone proves neither rendering nor hit-testing. This API is private and may change between OS builds.
- In transaction mode, the submitting app creates a retained SkyLight transaction, calls `SLSTransactionSetWindowWarp`, commits and releases. The same path clears the mesh. Submission status zero in this mode means the app issued the commit. It provides no confirmation of rendering.

## Observed on this Mac

The 15.06.12 desktop recording and matching direct-mode log show the following with SIP enabled.

- At 6.65 seconds the Blancmange window bends around the grab. The log shows a normal hit area after release.
- At 15.6 seconds the Blancmange White window remains rectangular and its ring stays centered during calibration. Its three hit samples stay `[true, true, false]` before, during and after the warp request, despite the direct call returning zero.
- The click ending calibration landed about 120 points above the ring. The updated interactive probe ignores clicks outside the two possible ring positions. The recording did not test Blancmange's calibration.

The subsequent `make compare` desktop log recorded the expected shift and restoration for Blancmange with **both APIs**. Blancmange White's hit area stayed unchanged with both. This comparison measured hit geometry. Only the direct run above has a corresponding visual observation.

The same-window owner control then shifted Blancmange White's hit area with both APIs. The new cooperative `make probe` run passed for both windows, including 165 motion submissions from Blancmange White, a successful calibration shift and restoration.

## Compare the submitting processes

Run `make investigate` with both windows uncovered. Blancmange checks both windows as before. After the white window returns to its baseline hit area, Blancmange White applies the same fixed shift to that same window for two seconds. Blancmange measures both phases. Each run also queries the rights reported for the two test windows without changing them.

Read the two `Same window` lines in `.build/investigate.log`. If the controller shows `unchanged` and the owner shows `shifted`, the target itself supports the warp and the outcome depends on the submitting connection. If both show `unchanged`, investigate the target's rendering or measurement before attributing the result to permissions. A completed comparison can report an unchanged hit area. A missing phase or failed restoration makes the comparison incomplete.

See [Compositor findings](Compositor.md) for the disassembly evidence and the limits of these measurements.

Related reading includes [Jello's spring model](https://iamdeco.de/projects/wobbly-windows/), [a historical window warp sample](https://github.com/sailesha/CGSSetWindowWarp-Sample/blob/master/windowAnimation.mm), and [the Dock mesh investigation](https://www.raphaelsalaja.com/work/genie).
