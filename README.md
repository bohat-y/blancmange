# Blancmange

Two macOS windows that wobble like jelly. An experiment with the macOS compositor and Metal.

![The two windows being dragged, twisted, pushed together and snapped to the screen edges](docs/demo.webp)

The black window and the white one belong to two separate apps. Drag them, squash them together, twist them with two fingers, or close one and watch it burn.

- **Compositor.** Each app bends its own window through the private SkyLight framework, sending the move and the mesh together on every frame. [Notes](docs/compositor.md)
- **Metal.** One shader draws the cloth in the windows and another burns them like paper. [Notes](docs/metal.md)
- **Motion sensors.** The windows feel the laptop move. Tilt a MacBook and they sag toward the low side, driven by its built-in accelerometer and gyro. Start it with `TILT=1 make run`. [Notes](docs/getting-started.md#tilt)

## Run it

You need an Apple silicon Mac with Xcode.

```sh
make run
```

[Getting started](docs/getting-started.md) covers the gestures, the keys and the other demos.

This relies on private macOS APIs, so a system update can break it. It was built and tested on macOS 15.8.3 with SIP on.
