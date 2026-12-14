#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

export GIT_TERMINAL_PROMPT=0
state="$PWD/.benchmark"
source="$state/silent-flow"
revision=44b4f9fdfd7cb5939150a4db3bdcfd840e6f0c42

commands=(git)
if [[ "${1:-}" != --source-only ]]; then
    commands+=(curl uv swift)
fi
for command in "${commands[@]}"; do
    command -v "$command" >/dev/null || { echo "Install $command first." >&2; exit 1; }
done

mkdir -p "$state"
if [[ ! -d "$source/.git" ]]; then
    git init -q "$source"
fi
if [[ "$(git -C "$source" rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]]; then
    echo "Fetching SilentFlow"
    git -C "$source" fetch -q --depth 1 https://github.com/ahosseini06/silent-flow.git "$revision"
    git -C "$source" checkout -q --detach FETCH_HEAD
fi

if [[ "${1:-}" == --source-only ]]; then
    exit 0
fi

echo "Building the video probe"
swift build --quiet --package-path "$source" --scratch-path "$state/swift" -c release
echo "Installing the inference runtime"
UV_CACHE_DIR="$state/uv-cache" UV_PYTHON_INSTALL_DIR="$state/python" \
    uv sync --project "$source/inference" --python 3.12 --frozen --quiet

fetch() {
    local repo="$1" file="$2" dest="$state/models/$3/$2"
    if [[ ! -s "$dest" ]]; then
        mkdir -p "$(dirname "$dest")"
        echo "Downloading $repo/$file"
        curl --fail --location --silent --show-error --retry 2 --output "$dest.part" \
            "https://huggingface.co/$repo/resolve/main/$file"
        mv "$dest.part" "$dest"
    fi
}

for file in model.json model.pth; do
    fetch Amanvir/LRS3_V_WER19.1 "$file" vsr
    fetch Amanvir/lm_en_subword "$file" lm
done
echo "Benchmark dependencies are ready."
