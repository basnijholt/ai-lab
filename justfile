# Configuration
cmake_flags := '-DGGML_CUDA=ON -DGGML_NATIVE=ON -DCMAKE_CUDA_ARCHITECTURES="86"'
build_jobs := "4"
build_release := "nice -n 19 cmake --build build --config Release -j " + build_jobs

# Aliases
alias b := build
alias r := rebuild
alias s := sync
alias c := clean
alias cs := commit-submodules

default:
    @just --list

# ==========================================
# Aggregate Commands
# ==========================================

# Build the llama.cpp variants and Ollama
build: build-llama build-ik build-ollama install-bin

# Rebuild the llama.cpp variants and Ollama incrementally
rebuild: rebuild-llama rebuild-ik rebuild-ollama install-bin

# Update the core repositories (Strata and Glimmer Turbo are managed separately)
sync: sync-llama sync-ik sync-ollama sync-kokoro sync-agent-cli sync-comfyui

# Clean the llama.cpp and Ollama build artifacts
clean: clean-llama clean-ik clean-ollama
	rm -rf bin/

# Commit submodule updates after sync
commit-submodules:
    #!/usr/bin/env bash
    set -euo pipefail
    git add external/
    if git diff --cached --quiet -- external/; then
        echo "No submodule changes to commit"
        exit 0
    fi
    modules=$(git diff --cached --name-only -- external/ | xargs -n1 basename | paste -sd, -)
    git commit -m "chore: update submodules - $modules"

# ==========================================
# Helpers
# ==========================================

install-bin:
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p bin
    echo "Linking binaries to bin/..."

    # Clean up old binaries/libraries
    find bin -maxdepth 1 -type l -delete

    # Common exclusions for libraries
    EXCLUDE="-E *.so -E *.so.* -E *.dylib -E *.dll -E *.a"

    # Link llama.cpp binaries (standard names)
    fd --type x --absolute-path $EXCLUDE . external/llama.cpp/build/bin --exec ln -sf {} bin/ 2>/dev/null || true

    # Link ik_llama.cpp binaries (prefixed with ik-)
    fd --type x --absolute-path $EXCLUDE . external/ik_llama.cpp/build/bin 2>/dev/null | while read -r file; do
        ln -sf "$file" "bin/ik-$(basename "$file")"
    done || true

    # Link Ollama binary
    if [ -x external/ollama/ollama ]; then ln -sf -- "$(realpath -- external/ollama/ollama)" bin/; fi

    for exe in external/Strata/{build-q4-lite/strata-qwen4-gguf,build-vision/bin/strata-vision}; do
        if [ -x "$exe" ]; then ln -sf -- "$(realpath -- "$exe")" bin/; fi
    done


# ==========================================
# Agent CLI
# ==========================================

sync-agent-cli:
    cd external/agent-cli && git checkout main && git pull origin main

# ==========================================
# Kokoro TTS
# ==========================================

# Start the Kokoro FastAPI server (GPU)
start-kokoro:
    if [ "${AI_LAB_NIX_SHELL:-}" = 1 ]; then ./scripts/start-kokoro.sh; else nix-shell -I nixpkgs=flake:nixpkgs shell.nix --run ./scripts/start-kokoro.sh; fi

sync-kokoro:
    cd external/Kokoro-FastAPI && git checkout master && git pull origin master

# ==========================================
# Faster Whisper
# ==========================================

# Start the faster-whisper server (GPU)
[positional-arguments]
start-faster-whisper *args:
    #!/usr/bin/env bash
    unset VIRTUAL_ENV
    if [[ "${AI_LAB_NIX_SHELL:-}" != 1 ]]; then
        printf -v cmd '%q ' exec just start-faster-whisper "$@"
        exec nix-shell -I nixpkgs=flake:nixpkgs shell.nix --run "$cmd"
    fi
    export LD_LIBRARY_PATH="${WHISPER_CUDA_LD_LIBRARY_PATH:?Missing Faster Whisper CUDA library path}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    exec uv run --project external/agent-cli --python "$(command -v python3.12)" --locked --no-default-groups --extra faster-whisper agent-cli server asr --backend faster-whisper --device cuda --compute-type float16 --port 8811 --no-wyoming "$@"

# ==========================================
# Strata
# ==========================================

build-strata:
    ./scripts/strata.sh build "{{build_jobs}}"

deploy-strata:
    ./scripts/strata.sh deploy

[positional-arguments]
prepare-strata-qwen4 *args:
    ./scripts/prepare-strata-qwen4.sh "$@"

[positional-arguments]
prepare-strata-qwen4-uncensored *args:
    ./scripts/prepare-strata-qwen4.sh --uncensored "$@"

clean-strata:
    ./scripts/strata.sh clean

sync-strata:
    ./scripts/strata.sh sync

# ==========================================
# Glimmer Turbo
# ==========================================

# Build the pinned CUDA image for pc
build-glimmer-turbo:
    ./scripts/glimmer-turbo.sh build

# Install the launcher, optionally selecting a matching local image
[positional-arguments]
deploy-glimmer-turbo *args:
    ./scripts/glimmer-turbo.sh deploy "$@"

# ==========================================
# llama.cpp
# ==========================================

build-llama:
    cd external/llama.cpp && nice -n 19 cmake -B build {{cmake_flags}} -DGGML_BLAS=ON && {{build_release}}

rebuild-llama:
    cd external/llama.cpp && {{build_release}}

clean-llama:
    rm -rf external/llama.cpp/build

sync-llama:
    cd external/llama.cpp && git checkout master && git pull origin master

# ==========================================
# ik_llama.cpp
# ==========================================

build-ik:
    cd external/ik_llama.cpp && nice -n 19 cmake -B build {{cmake_flags}} && {{build_release}}

rebuild-ik:
    cd external/ik_llama.cpp && {{build_release}}

clean-ik:
    rm -rf external/ik_llama.cpp/build

# Select upstream directly: its history diverged from the previously pinned commit.
sync-ik:
    cd external/ik_llama.cpp && git fetch origin main && git switch --detach FETCH_HEAD

# ==========================================
# Ollama
# ==========================================

build-ollama: rebuild-ollama

_configure-ollama:
    cd external/ollama && nice -n 19 cmake -B build -G 'Unix Makefiles' -DOLLAMA_LLAMA_BACKENDS=cuda_v13 -DOLLAMA_VERSION="$(git describe --tags --first-parent --abbrev=7 --long --always)" -DGGML_NATIVE=OFF -DCMAKE_CUDA_ARCHITECTURES=86

# Run the CPU/Go and CUDA sub-builds sequentially; nested Make shares the jobserver.
rebuild-ollama: _configure-ollama
    cd external/ollama && GOMAXPROCS=1 {{build_release}} --target ollama-local
    cd external/ollama && {{build_release}} --target ollama-llama-server-backends

clean-ollama:
    rm -rf external/ollama/build external/ollama/ollama

sync-ollama:
    cd external/ollama && git checkout main && git pull origin main

# ==========================================
# ComfyUI
# ==========================================

# Install ComfyUI environment and dependencies
install-comfyui:
    #!/usr/bin/env bash
    set -e
    cd external/ComfyUI
    if [ -e custom_nodes/comfyui-manager ] || [ -L custom_nodes/comfyui-manager ]; then
        echo "Move the legacy custom_nodes/comfyui-manager checkout out of custom_nodes before installing the integrated Manager." >&2
        exit 1
    fi

    unset VIRTUAL_ENV
    py=.venv-comfyui/bin/python
    if [ ! -x "$py" ]; then uv venv --python "$(command -v python3.12)" .venv-comfyui; fi
    uv pip install --python "$py" --index https://download.pytorch.org/whl/cu130 \
        --upgrade-package torch --upgrade-package torchvision --upgrade-package torchaudio \
        torch torchvision torchaudio pip opencv-python-headless -r requirements.txt -r manager_requirements.txt
    uv pip install --python "$py" --no-build-isolation sageattention  # Used by ComfyUI-WanVideoWrapper
    echo "ComfyUI installation complete in .venv-comfyui."

# Login to Hugging Face (for downloading restricted models)
login-hf:
    @echo "Please paste your Hugging Face token when prompted."
    @external/ComfyUI/.venv-comfyui/bin/hf auth login

# Start ComfyUI server
start-comfyui:
    cd external/ComfyUI && .venv-comfyui/bin/python main.py --listen --enable-manager

# Update ComfyUI (Manager is installed from manager_requirements.txt)
sync-comfyui:
    cd external/ComfyUI && git checkout master && git pull --ff-only origin master
