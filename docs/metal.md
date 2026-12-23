# Metal notes

SkyLight bends the window. Metal draws what is inside it. Numbers are from an M4 Pro on macOS 15.8.3.

## Cloth

[`Cloth.metal`](../Sources/Rendering/Cloth.metal) draws slow folds as engraved lines that swell with the light. The black window prints the lit side in white, and the white window prints the shade in black.

- The folds are shaded on an 8-point vertex grid. Only the lines are worked out per pixel. A full 6K frame takes about 0.4 ms on the GPU.
- The lines are 16 points apart. Finer ones smear to gray in a compressed screen recording.
- On displays faster than 90 Hz the picture is drawn on every second refresh. The window still moves and bends on every one.

Without Metal the windows fall back to AppKit drawing. To see that version, build and then run:

```sh
.build/Blancmange.app/Contents/MacOS/Blancmange --cpu
```

## Burn

[`Burn.metal`](../Sources/Rendering/Burn.metal) first works out when the fire reaches each point of the window. Every frame then compares that map with the clock, so the ragged edge, scorching, embers, flames, sparks and ash all follow the same fire. The window grows by a transparent margin to give the flames room.

## Mesh on the CPU

The springs run on a 5 × 5 grid, refined to 17 × 17 for the compositor. SkyLight takes the mesh as a CPU pointer, so a compute shader has to send its result back. `make meshbench` compares the two after checking that they agree:

| | Median | 95th percentile |
| --- | --- | --- |
| CPU | 1.6 µs | 2.0 µs |
| Metal and back | 93 µs | 133 µs |

The live path stays on the CPU.

## Frame pacing

`make pacing` runs the demo and logs the gaps between presented Metal frames in `.build/pacing.log`, every 60 frames. A steady 60 Hz reads as 16.67 ms. A much higher maximum means a hitch, a covered window or a refresh rate change. This only covers the Metal layer, because SkyLight does not report when a bend reached the screen.

## Counters

**F** shows these in either window.

| Counter | Meaning |
| --- | --- |
| FPS | Pictures drawn per second |
| Hz mesh | Meshes sent to SkyLight per second. Sent does not prove shown. |
| ms submit | Time from a drag event to the end of its warp call, without the time to reach the screen |
| kB/s | Mesh data sent per second. A 17 × 17 grid is 4,624 bytes. |
