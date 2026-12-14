# Dexter-1 on Apple Silicon

Run from the repository root with Git, Swift and `uv` available.

```sh
make benchmark-dexter
```

The first run fetches a pinned [Dexter server](https://github.com/Steelman-Labs/dexter/tree/959f53a545d23359ad28ee374ba9b7fcd1718692), its locked Python 3.13 dependencies and the [Dexter-1 0.8B checkpoint](https://huggingface.co/SteelmanLabs/Dexter-1-0.8B/tree/145b45ae6225c1623f0da38c93705b7cb0a6a4c6).
The weights alone require 4.43 GB of disk space. The checkout, virtual environment and model are under
`.build/dexter`. To rerun from cache, run `HF_HUB_OFFLINE=1 UV_OFFLINE=1 make benchmark-dexter`.
The script calls MLX in-process. It opens no server, reads no display and sends no input events.

Each of 40 trials uses the preceding fixture and the current one, simulated 200 ms apart.
The first trial repeats the initial frame. Each starts with a stationary cursor at screen
center and no pressed buttons. The task is to click Export. The benchmark scores the
normalized pointer head against the **current** button bounds, ignoring the action sequence.
An impossible status is correct for a missing button. Dexter has no duplicate class, so
abstaining on duplicates is reported separately and earns no classification credit.
A completion before any action earns no credit. A false proposal is a predicted point
outside the unique target or on a frame without a unique target. It is not a click.

Compare `singleHits` against the 24 unique targets separately from the overall score.
This is a single-step grounding test under abrupt changes, not a measure of closed-loop
task success. Timing covers the runner including JPEG decoding, preprocessing, inference
and output conversion. It excludes fixture generation, JPEG encoding, history construction
and model loading. Warm nearest-rank percentiles exclude the first call.
Per-trial JSON goes to stderr and the summary goes to stdout.

## Does the preceding frame matter?

Run `make benchmark-dexter` for the changing sequence. For the control, use
`.build/release/OpenSkyDive --fixtures | bash Scripts/dexter.sh --static`.
This keeps the same 40 cases and supplies each current image twice.

On an M5 Pro with BF16 MLX, changing frames yielded 11 hits out of 24 unique
buttons, zero of eight missing targets rejected and zero of eight duplicate
cases declined. An offline run reproduced the counts. With identical pairs,
the model hit 16 of 24, rejected all eight missing targets and still proposed
a point on every duplicate. Warm medians were 199.8 ms for the first changing
run and 200.6 ms for the identical pairs.

The abrupt jumps between fixtures affect this score. Neither condition tests
a continuous cursor trajectory. Keep the model isolated from live input while
evaluating realistic motion and explicit ambiguity handling.
