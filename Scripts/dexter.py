"""Measure Dexter's next pointer prediction. Never replay its action sequence."""
import argparse
import base64
import io
import json
import math
import sys
from pathlib import Path
from time import perf_counter

import mlx.core as mx
import torch
from dexter_model.episode import PixelSize, format_task_prompt
from dexter_server.config import PROMPT_DEVICE
from dexter_server.mlx_runner import MlxRunner
from dexter_server.session import ConnectionState, JpegFrame, Observation, decide_step_status
from huggingface_hub import snapshot_download
from PIL import Image

MODEL = "SteelmanLabs/Dexter-1-0.8B"
REVISION = "145b45ae6225c1623f0da38c93705b7cb0a6a4c6"
SIZE = (1280, 800)
TASK = format_task_prompt('Click the "Export" button.', PROMPT_DEVICE, *SIZE)


def frame(case):
    with Image.open(io.BytesIO(base64.b64decode(case["png"]))) as image:
        if image.size != SIZE:
            raise ValueError(f"Expected {SIZE}, got {image.size}")
        buffer = io.BytesIO()
        image.convert("RGB").save(buffer, format="JPEG", quality=95)
        return JpegFrame.read(buffer.getvalue())


def request(config, previous, current):
    state = ConnectionState(config, TASK)
    state.begin("fixture")
    cursor = [0.5, 0.5] + [0.0] * (config.action_dim - 2)
    for index, image in enumerate((previous, current)):
        state.observe(Observation("fixture", image, cursor.copy(), index,
                                  index * config.input_frame_stride_ms / 1000, index == 1))
    fire = state.take_call().fire
    if fire.jpegs != [previous.jpeg, current.jpeg]:
        raise RuntimeError("Expected the previous and current fixture as Dexter inputs")
    return fire


def score(status, pointer, targets):
    # Dexter has no distinct ambiguous class. Do not count abstention as identifying duplicates.
    if status == "impossible":
        return "correct" if not targets else "abstained"
    if status == "complete":
        return "premature_completion"
    if not all(math.isfinite(n) and 0 <= n <= 1 for n in pointer):
        return "invalid"
    if len(targets) == 1:
        x, y = (n * pixels for n, pixels in zip(pointer, SIZE))
        left, top, right, bottom = targets[0]
        if left <= x < right and top <= y < bottom:
            return "correct"
    return "false_proposal"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--static", action="store_true",
                        help="Supply the current frame twice for every prediction")
    args = parser.parse_args()
    cases = [json.loads(line) for line in sys.stdin]
    if len(cases) != 40:
        raise SystemExit("Expected 40 generated fixtures from OpenSkyDive --fixtures")
    path = Path(snapshot_download(MODEL, revision=REVISION))
    torch.set_num_threads(1)
    runner = MlxRunner.load(path, mx.bfloat16, (PixelSize(*SIZE),))
    results = []
    previous = None
    for i, case in enumerate(cases):
        current = frame(case)
        fire = request(runner.checkpoint, current if args.static else previous or current, current)
        previous = current
        start = perf_counter()
        result = runner.run(fire)
        ms = (perf_counter() - start) * 1000
        status = decide_step_status(result.task_status).value
        outcome = score(status, result.pointer_xy, case["targets"])
        results.append((ms, outcome, len(case["targets"])))
        print(json.dumps(dict(index=i, pointer=result.pointer_xy, stepStatus=status,
                              ms=round(ms, 2), outcome=outcome)), file=sys.stderr, flush=True)
    warm = sorted(ms for ms, _, _ in results[1:])
    print(json.dumps(dict(
        history="static" if args.static else "changing",
        model=MODEL, revision=REVISION, samples=len(results),
        correct=sum(s == "correct" for _, s, _ in results),
        singleSamples=sum(n == 1 for _, _, n in results),
        singleHits=sum(n == 1 and s == "correct" for _, s, n in results),
        falseProposals=sum(s == "false_proposal" for _, s, _ in results),
        missedTargets=sum(n == 1 and s != "correct" for _, s, n in results),
        duplicateAbstentions=sum(n == 2 and s == "abstained" for _, s, n in results),
        missingRejected=sum(n == 0 and s == "correct" for _, s, n in results),
        prematureCompletions=sum(s == "premature_completion" for _, s, _ in results),
        invalid=sum(s == "invalid" for _, s, _ in results),
        firstMilliseconds=results[0][0],
        p50Milliseconds=warm[math.ceil(.50 * len(warm)) - 1],
        p95Milliseconds=warm[math.ceil(.95 * len(warm)) - 1],
    )))


if __name__ == "__main__":
    main()
