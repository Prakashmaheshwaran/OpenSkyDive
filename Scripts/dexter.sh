#!/bin/bash
# Feed OpenSkyDive --fixtures on stdin. Only the upstream inference server package is installed.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cache="$root/.build/dexter"
source_dir="$cache/src"
revision=959f53a545d23359ad28ee374ba9b7fcd1718692
if [[ ! -d "$source_dir/.git" ]]; then
    git init -q "$source_dir"
fi
if ! git -C "$source_dir" rev-parse --verify HEAD >/dev/null 2>&1; then
    git -C "$source_dir" fetch --depth 1 https://github.com/Steelman-Labs/dexter.git "$revision"
    git -C "$source_dir" checkout -q --detach FETCH_HEAD
fi
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    echo "Unexpected Dexter source revision in $source_dir" >&2
    exit 1
fi
export HF_HOME="$cache/hf"
cd "$source_dir/server"
uv sync --frozen --no-dev --project "$source_dir/server" </dev/null
exec .venv/bin/python "$root/Scripts/dexter.py" "$@"
