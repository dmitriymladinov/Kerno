#!/bin/bash
set -euo pipefail

BASE="$HOME/Library/Application Support/com.kerno.app/offline-translator"
MODELS="$BASE/models"
ARCH="$(uname -m)"
WORKER_SRC="${1:-}"
mkdir -p "$MODELS"

if [ -n "$WORKER_SRC" ] && [ -f "$WORKER_SRC" ]; then
    cp "$WORKER_SRC" "$BASE/worker.py"
    chmod +x "$BASE/worker.py"
fi

if [ "$ARCH" = "arm64" ]; then
    echo "STAGE:python"
    if [ ! -x "$BASE/py312/bin/python3" ]; then
        curl -fsSL --retry 3 \
            "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-aarch64-apple-darwin-install_only.tar.gz" \
            -o "$BASE/py312.tar.gz"
        rm -rf "$BASE/py312" "$BASE/python"
        tar -xzf "$BASE/py312.tar.gz" -C "$BASE"
        mv "$BASE/python" "$BASE/py312"
        rm -f "$BASE/py312.tar.gz"
    fi

    echo "STAGE:runtime"
    if [ ! -x "$BASE/mlx-venv/bin/python" ]; then
        "$BASE/py312/bin/python3" -m venv "$BASE/mlx-venv"
    fi
    "$BASE/mlx-venv/bin/pip" install --upgrade pip --quiet
    "$BASE/mlx-venv/bin/pip" install --upgrade "mlx-lm" "huggingface_hub" --quiet

    echo "STAGE:model"
    "$BASE/mlx-venv/bin/python" - <<'PY'
import os
from huggingface_hub import snapshot_download
target = os.path.expanduser(
    "~/Library/Application Support/com.kerno.app/offline-translator/models/translategemma_4b_4bit"
)
snapshot_download(
    repo_id="mlx-community/translategemma-4b-it-4bit",
    local_dir=target,
)
PY
    test -f "$MODELS/translategemma_4b_4bit/config.json"
    ls "$MODELS/translategemma_4b_4bit/"*.safetensors >/dev/null
    echo "STAGE:done"
else
    echo "STAGE:python"
    if [ ! -x "$BASE/py312/bin/python3" ]; then
        curl -fsSL --retry 3 \
            "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.12.16%2B20261215-x86_64-apple-darwin-install_only.tar.gz" \
            -o "$BASE/py312.tar.gz"
        rm -rf "$BASE/py312" "$BASE/python"
        tar -xzf "$BASE/py312.tar.gz" -C "$BASE"
        mv "$BASE/python" "$BASE/py312"
        rm -f "$BASE/py312.tar.gz"
    fi

    echo "STAGE:runtime"
    if [ ! -x "$BASE/venv/bin/python" ]; then
        "$BASE/py312/bin/python3" -m venv "$BASE/venv"
    fi
    "$BASE/venv/bin/pip" install --upgrade pip --quiet
    # Ready-made packages only: building one from source needs developer tools.
    "$BASE/venv/bin/pip" install --upgrade --only-binary=:all: ctranslate2 sentencepiece --quiet

    echo "STAGE:model"
    # Every language goes through English, so each one needs two small models.
    for item in en_ru-1_9 ru_en-1_9 en_ro-1_9 ro_en-1_9 en_de-1_3 de_en-1_3 en_es-1_0 es_en-1_9 \
                en_fr-1_9 fr_en-1_9 en_pb-1_9 pb_en-1_9 en_zh-1_9 zh_en-1_9 en_ja-1_1 ja_en-1_1 \
                en_ko-1_1 ko_en-1_1 en_hi-1_1 hi_en-1_1; do
        pair="${item%%-*}"
        if [ -f "$MODELS/$pair/model/model.bin" ]; then continue; fi
        curl -fsSL --retry 3 "https://argos-net.com/v1/translate-$item.argosmodel" -o "$MODELS/$pair.zip"
        "$BASE/venv/bin/python" - "$MODELS/$pair.zip" "$MODELS/$pair" <<'PY'
import os, shutil, sys, zipfile
archive, target = sys.argv[1:]
partial = target + ".partial"
shutil.rmtree(partial, ignore_errors=True)
os.makedirs(os.path.join(partial, "model"))
with zipfile.ZipFile(archive) as z:
    for name in z.namelist():
        parts = name.split("/")[1:]
        # Only the translation model and its tokenizer; the rest of the package is not used.
        if parts in (["sentencepiece.model"], ["bpe.model"]) or (len(parts) == 2 and parts[0] == "model" and parts[1] not in ("", "..")):
            with z.open(name) as src, open(os.path.join(partial, *parts), "wb") as dst:
                shutil.copyfileobj(src, dst)
shutil.rmtree(target, ignore_errors=True)
os.rename(partial, target)
os.remove(archive)
PY
    done
    echo "STAGE:done"
fi
