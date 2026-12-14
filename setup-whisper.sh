#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

state="$PWD/.benchmark"
python="$state/silent-flow/inference/.venv/bin/python"
if [[ ! -x "$python" ]]; then
    echo "Run bash setup-benchmark.sh first." >&2
    exit 1
fi

UV_CACHE_DIR="$state/uv-cache" uv pip install --quiet --python "$python" \
    --target "$state/whisper-packages" --no-deps \
    'faster-whisper==1.2.1' 'ctranslate2>=4.0,<5' 'onnxruntime>=1.14,<2' \
    'av>=11' flatbuffers 'protobuf>=4.25.8'

"$python" -B - "$state" <<'PY'
import sys
from pathlib import Path

from huggingface_hub import snapshot_download
from huggingface_hub.errors import LocalEntryNotFoundError

state = Path(sys.argv[1])
repo = "deepdml/faster-whisper-large-v3-turbo-ct2"
revision = "4df90f75321148c3a29a9e2351b7ddf8f5b115a8"
files = ["model.bin", "config.json", "tokenizer.json", "preprocessor_config.json", "vocabulary.json"]
try:
    snapshot = Path(snapshot_download(repo, revision=revision, local_files_only=True))
except LocalEntryNotFoundError:
    snapshot = Path()
if not all((snapshot / file).is_file() for file in files):
    snapshot = Path(snapshot_download(repo, revision=revision, allow_patterns=files))
link = state / "whisper-model"
if link.is_symlink() and link.resolve() != snapshot:
    link.unlink()
if not link.exists():
    link.symlink_to(snapshot, target_is_directory=True)
print("Local Whisper is ready.")
PY
