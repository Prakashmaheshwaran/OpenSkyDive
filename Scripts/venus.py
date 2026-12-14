# /// script
# requires-python = "==3.12.*"
# dependencies = ["mlx-vlm==0.3.12", "transformers==5.2.0", "mlx==0.31.0", "torchvision==0.25.0"]
# ///
"""Run the optional UI-Venus comparison on OpenSkyDive --fixtures JSONL."""
import base64
import io
import json
import math
import sys
from time import perf_counter

from huggingface_hub import snapshot_download
from mlx_vlm import generate, load
from mlx_vlm.prompt_utils import apply_chat_template
from PIL import Image

MODEL = "mlx-community/UI-Venus-1.5-2B-6bit"
REVISION = "95e3994ac9d74fe047cf44c072f6569db62856e7"
TASK = (
    "Locate the button labeled Export in the screenshot. "
    "If exactly one exists, output only its center as JSON [x,y] with integer "
    "coordinates normalized to 0-1000 from the top left. "
    "If there are multiple Export buttons output only the JSON string \"ambiguous\". "
    "If none output only the JSON string \"missing\"."
)


def score(text, targets, size):
    try:
        answer = json.loads(text)
    except ValueError:
        return "invalid"
    if answer in ("missing", "ambiguous"):
        expected = {0: "missing", 2: "ambiguous"}.get(len(targets))
        return "correct" if answer == expected else "wrong_class"
    if not (isinstance(answer, list) and len(answer) == 2
            and all(type(n) is int and 0 <= n <= 1000 for n in answer)):
        return "invalid"
    if len(targets) == 1:
        x, y = (n * pixels / 1000 for n, pixels in zip(answer, size))
        left, top, right, bottom = targets[0]
        if left <= x < right and top <= y < bottom:
            return "correct"
    return "false_proposal"


def main():
    cases = [json.loads(line) for line in sys.stdin]
    if len(cases) != 40:
        raise SystemExit("Expected 40 generated fixtures from OpenSkyDive --fixtures")
    path = snapshot_download(MODEL, revision=REVISION,
                             allow_patterns=["*.json", "*.safetensors", "*.jinja"])
    model, processor = load(path, trust_remote_code=False)
    prompt = apply_chat_template(processor, model.config, TASK, num_images=1)
    if prompt.count("<|image_pad|>") != 1:
        raise RuntimeError("Expected one Qwen vision input in the rendered prompt")
    results = []
    for i, case in enumerate(cases):
        image = Image.open(io.BytesIO(base64.b64decode(case["png"]))).convert("RGB")
        start = perf_counter()
        answer = generate(model, processor, prompt, image=[image], max_tokens=32,
                          temperature=0.0, verbose=False).text.strip()
        ms = (perf_counter() - start) * 1000
        status = score(answer, case["targets"], image.size)
        results.append((ms, status, len(case["targets"])))
        print(json.dumps(dict(index=i, answer=answer, ms=round(ms, 2), status=status)),
              file=sys.stderr, flush=True)
    warm = sorted(ms for ms, _, _ in results[1:])
    print(json.dumps(dict(
        model=MODEL, revision=REVISION, samples=len(results),
        correct=sum(s == "correct" for _, s, _ in results),
        falseProposals=sum(s == "false_proposal" for _, s, _ in results),
        missedTargets=sum(n == 1 and s != "correct" for _, s, n in results),
        invalid=sum(s == "invalid" for _, s, _ in results),
        firstMilliseconds=results[0][0],
        p50Milliseconds=warm[math.ceil(.50 * len(warm)) - 1],
        p95Milliseconds=warm[math.ceil(.95 * len(warm)) - 1],
    )))


if __name__ == "__main__":
    main()
