# Getting started

You need an Apple silicon Mac and Xcode with its Metal compiler. Run everything from the repository folder, in a Terminal on the desktop.

```sh
make run
```

This builds and signs both apps in `.build/`, then opens the two windows on the display your terminal is on. No permissions or SIP changes are needed.

## Things to try

| Do this | What happens |
| --- | --- |
| Drag a window and flick it | It trails the pointer, then wobbles to a stop. |
| Push one window into the other | Both flatten along the shared edge and bulge at the free sides. |
| Drag a window to a screen edge or corner | It fills half or a quarter of the screen. |
| Pinch or spread two fingers on it | It squeezes or stretches, then springs back. |
| Turn two fingers on it | It twists, with a haptic click every 5 degrees. |
| Press harder while dragging | It dents around the pointer. Needs a Force Touch trackpad. |
| Click the left button | The window burns. |

Connect an external trackpad before starting.

## Keys

| Key | Action |
| --- | --- |
| **D** | Show the physics grid. The ring marks the point you are holding. |
| **F** | Show the live [counters](metal.md#counters). |
| **H** | Bend the window by a known 64 points, to [check clicks](compositor.md#checking-clicks). |
| **Esc** | Drop the current warp. |
| **Q** | Quit. In the black window this ends both apps. |

## Tilt

```sh
TILT=1 make run
```

On a MacBook, the windows slump toward the low side and jiggle when you move the laptop. The position about a second after launch counts as level. The accelerometer and gyro are read through undocumented IOKit HID reports, with no root access.

## Settings

Set these in front of `make run`.

| Variable | Default | Effect |
| --- | --- | --- |
| `JELLY_BURN` | 2.2 | Seconds the fire takes on a default-size window |
| `JELLY_TILT_GAIN` | 10 | Strength of the tilt |
| `JELLY_TILT_BOUNCE` | 0.6 | How long the tilt jiggles, from 0 to 1 |

## Other commands

| Command | What it does |
| --- | --- |
| `make demo` | Moves both windows once by itself. Click or press Esc to interrupt. |
| `make collide` | Presses black into white and pulls back. |
| `make finder` | Opens a jelly copy of a real Finder window. |
| `make debug` | Starts with the physics grid on. |
| `make test` | Runs the tests. No display needed. |
| `make build` | Builds without running. |

The [compositor](compositor.md#experiments) and [Metal](metal.md#frame-pacing) notes cover the measuring commands. Each command that opens windows saves its output in `.build/`, for example `.build/run.log`.

## The Finder copy

`make finder` needs macOS 15.2 or newer. Open a Finder window, run the command and pick that window in the sharing picker.

You get a live copy to drag around. The original stays where it is, and buttons and files inside the copy are only pixels. Frames stay in memory. Press **Q** or **Esc** to stop.
