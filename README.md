# OpenSkyDive

An independent Swift experiment in low-latency desktop automation on macOS.
The first prototype finds text on the main display and prints a proposed click.
It never moves the pointer, types, or clicks.

## Try the simulation

Use macOS 14 or later with Swift 6 and Apple's command line tools.

```sh
git clone https://github.com/Prakashmaheshwaran/OpenSkyDive.git
cd OpenSkyDive
swift run
```

The demo produces 12 synthetic frames about 80 ms apart and simulates 190 ms
of processing per frame. Watch the frame numbers skip ahead. While the consumer
is busy, a single pending slot keeps the newest frame. The timings illustrate
queue behavior and do not measure model performance.

## Find a label on screen

Make a unique label visible on your main display, then run the command from
a terminal on another display or hide the terminal to avoid matching its text.

```sh
swift run OpenSkyDive --find "Continue"
```

This mode requires Screen Recording permission. ScreenCaptureKit samples the
whole main display 12 times. Apple Vision reads each image locally. The program
prints the center of a single exact, case-insensitive text match in image pixels
from the top left. It skips missing or ambiguous matches and discards proposals
500 ms or older. A text match does not establish that a control is clickable.

The program keeps frames in memory, writes no screenshots to disk, and makes
no network requests. No API key is required.

## Contributing

Run `make check` to build and test OCR with generated images, coordinate conversion,
ambiguity handling, buffering, and the age cutoff. No screen access is needed.
Please include a reproducible example with changes to the pipeline.

Next steps include change detection, Accessibility verification of targets,
and a model adapter. Real input will need explicit opt-in and an interrupt control.

Independent project, unaffiliated with OpenAI or other similarly named projects.
Released under the [MIT license](LICENSE).
