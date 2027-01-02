#!/bin/bash
set -euo pipefail

BASE="$HOME/Library/Application Support/com.kerno.app/offline-translator"
MODELS="$BASE/models"
ARCH="$(uname -m)"
WORKER_SRC="${1:-}"
mkdir -p "$MODELS"

# Kerno reads lines like PROGRESS:<bytes ready>:<bytes in total> to show how much is left.
WATCHER=""
stop_watcher() {
    if [ -n "$WATCHER" ]; then
        kill "$WATCHER" 2>/dev/null || true
        wait "$WATCHER" 2>/dev/null || true
        WATCHER=""
    fi
}
trap stop_watcher EXIT
# watch_file <file> <bytes ready before it> <bytes in total>; ends by itself together with this script.
watch_file() {
    while kill -0 $$ 2>/dev/null; do
        echo "PROGRESS:$(( $2 + $(stat -f%z "$1" 2>/dev/null || echo 0) )):$3"
        sleep 0.5
    done &
    WATCHER=$!
}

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
import glob, os, threading
os.environ["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
from huggingface_hub import HfApi, snapshot_download
repo = "mlx-community/translategemma-4b-it-4bit"
target = os.path.expanduser(
    "~/Library/Application Support/com.kerno.app/offline-translator/models/translategemma_4b_4bit"
)
# A stopped download never continues its partial files, they would only take up space.
for path in glob.glob(os.path.join(glob.escape(target), ".cache/huggingface/download/*.incomplete")):
    os.remove(path)

finished = threading.Event()

def report():
    try:
        total = sum(f.size or 0 for f in HfApi().model_info(repo, files_metadata=True).siblings)
    except Exception:
        return  # Without the total size Kerno shows the stage only.
    while total and not finished.wait(0.5):
        ready = 0
        for folder, _, names in os.walk(target):
            for name in names:
                try:
                    info = os.stat(os.path.join(folder, name))
                except OSError:
                    continue
                # Space that is reserved but not written yet does not count.
                ready += min(info.st_size, info.st_blocks * 512)
        print(f"PROGRESS:{min(ready, total)}:{total}", flush=True)

reporter = threading.Thread(target=report, daemon=True)
reporter.start()
try:
    snapshot_download(repo_id=repo, local_dir=target)
finally:
    finished.set()
    reporter.join(2)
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
    # Package and its size in bytes.
    PACKAGES="
              en_ru-1_9:195746693 ru_en-1_9:156239112 en_ro-1_9:71049078 ro_en-1_9:70545301
              en_de-1_3:150508297 de_en-1_3:150512831 en_es-1_0:87503191 es_en-1_9:285208831
              en_fr-1_9:65472327 fr_en-1_9:66585033 en_pb-1_9:66179201 pb_en-1_9:69447841
              en_zh-1_9:70743021 zh_en-1_9:74481402 en_ja-1_1:120470284 ja_en-1_1:117155716
              en_ko-1_1:120789009 ko_en-1_1:118852077 en_hi-1_1:106752178 hi_en-1_1:102381771"
    TOTAL=0
    for entry in $PACKAGES; do TOTAL=$(( TOTAL + ${entry#*:} )); done
    READY=0
    for entry in $PACKAGES; do
        item="${entry%%:*}"
        size="${entry#*:}"
        pair="${item%%-*}"
        if [ -f "$MODELS/$pair/model/model.bin" ]; then READY=$(( READY + size )); continue; fi
        rm -f "$MODELS/$pair.zip"
        watch_file "$MODELS/$pair.zip" "$READY" "$TOTAL"
        curl -fsSL --retry 3 "https://argos-net.com/v1/translate-$item.argosmodel" -o "$MODELS/$pair.zip"
        stop_watcher
        READY=$(( READY + size ))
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
