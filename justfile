# Configuration
cmake_flags := '-DGGML_CUDA=ON -DGGML_BLAS=ON -DGGML_NATIVE=ON -DCMAKE_CUDA_ARCHITECTURES="86"'
build_release := "cmake --build build --config Release -j 24"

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

# Build all projects from scratch
build: build-llama build-ik build-ollama install-bin

# Rebuild all projects incrementally
rebuild: rebuild-llama rebuild-ik rebuild-ollama install-bin

# Update all repositories (git pull)
sync: sync-llama sync-ik sync-ollama sync-kokoro sync-agent-cli sync-comfyui

# Clean all build artifacts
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
    rm -rf bin/*

    # Common exclusions for libraries
    EXCLUDE="-E *.so -E *.so.* -E *.dylib -E *.dll -E *.a"

    # Link llama.cpp binaries (standard names)
    fd --type x --absolute-path $EXCLUDE . external/llama.cpp/build/bin --exec ln -sf {} bin/ 2>/dev/null || true

    # Link ik_llama.cpp binaries (prefixed with ik-)
    fd --type x --absolute-path $EXCLUDE . external/ik_llama.cpp/build/bin 2>/dev/null | while read -r file; do
        ln -sf "$file" "bin/ik-$(basename "$file")"
    done || true

    # Link Ollama binary
    fd --type x --absolute-path --max-depth 1 ollama external/ollama --exec ln -sf {} bin/ 2>/dev/null || true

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
    nix-shell --run ./scripts/start-kokoro.sh

sync-kokoro:
    cd external/Kokoro-FastAPI && git checkout master && git pull origin master

# ==========================================
# Faster Whisper
# ==========================================

# Start the faster-whisper server (GPU)
start-faster-whisper:
    nix-shell --run "uv run --script external/agent-cli/scripts/run_faster_whisper_server.py --device cuda --compute-type float16"

# ==========================================
# Strata
# ==========================================

strata_cuda_flags := "-DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS=-march=znver2 -DCMAKE_CXX_FLAGS=-march=znver2 -DCMAKE_CUDA_FLAGS=-Xcompiler=-march=znver2 -DCMAKE_CUDA_ARCHITECTURES=86-real -DCMAKE_CUDA_RUNTIME_LIBRARY=Shared"

build-strata:
    if [ -n "${IN_NIX_SHELL:-}" ]; then just _build-strata; else nix-shell -I nixpkgs=flake:nixpkgs shell.nix --run 'just _build-strata'; fi

_build-strata:
    #!/run/current-system/sw/bin/bash -e
    unset VIRTUAL_ENV
    cd external/Strata
    git apply --reverse --check ../../strata/strata.patch 2>/dev/null || git apply ../../strata/strata.patch
    cmake -S engine -B build-q4-lite -G Ninja {{strata_cuda_flags}} -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF -DSTRATA_NATIVE_EXPERTS=ON -DSTRATA_Q6K_EXPERTS=ON -DSTRATA_BUILD_INKLING=OFF -DSTRATA_GEOMETRY=q4_lite
    cmake --build build-q4-lite --target strata -j 8
    install -m755 build-q4-lite/strata build-q4-lite/strata-qwen4-gguf
    cmake -S terminal/tools/vision -B build-vision -G Ninja {{strata_cuda_flags}} -DSTRATA_VISION_CUDA=ON
    cmake --build build-vision --target strata-vision -j 8
    test -x .venv/bin/python || uv venv --python "$(command -v python3.12)" .venv
    uv pip install --python .venv/bin/python jinja2 numpy pillow psutil pyyaml regex requests tqdm truststore zstandard

[positional-arguments]
deploy-strata profile="/var/lib/strata/current":
    #!/run/current-system/sw/bin/bash -e
    parent=$(dirname -- "$1"); bin="$1/bin"; strata="$PWD/external/Strata"
    [[ -d "$parent" ]] || { echo "Missing $parent (dotfiles tmpfiles creates /var/lib/strata)." >&2; exit 1; }
    [[ ! -L "$1" && ! -L "$bin" ]] || { echo "Refusing to replace a symlink at $1 or $bin." >&2; exit 1; }
    for artifact in build-q4-lite/strata-qwen4-gguf build-vision/bin/strata-vision .venv/bin/python; do
        [[ -x "$strata/$artifact" ]] || { echo "Missing $strata/$artifact; run just build-strata." >&2; exit 1; }
    done
    mkdir -p -- "$bin"
    ln -sfnT -- "$strata/build-q4-lite/strata-qwen4-gguf" "$bin/strata-qwen4-gguf"
    ln -sfnT -- "$strata/build-vision/bin/strata-vision" "$bin/strata-vision"
    printf '#!/run/current-system/sw/bin/bash\nexec %q "$@"\n' "$PWD/scripts/prepare-strata-qwen4.sh" > "$bin/strata-prepare-qwen4"
    printf '#!/run/current-system/sw/bin/bash\nrepo=%q\n' "$PWD" > "$bin/strata-qwen4-server"
    cat >> "$bin/strata-qwen4-server" <<'SH'
    git -C "$repo/external/Strata" apply --reverse --check "$repo/strata/strata.patch" 2>/dev/null || { echo "Strata patch is not applied; run just build-strata." >&2; exit 1; }
    export STRATA_INLINE_IMAGES_ONLY=1 STRATA_LOCK_CONFIG=1
    printf -v cmd '%q ' exec "$repo/external/Strata/.venv/bin/python" "$repo/external/Strata/terminal/serve/server.py" --engine strata --config "$repo/strata/qwen4-35b-a3b.json" "$@"
    exec nix-shell -I nixpkgs=flake:nixpkgs "$repo/shell.nix" --run "$cmd"
    SH
    chmod +x -- "$bin/strata-prepare-qwen4" "$bin/strata-qwen4-server"
    echo "Deployed Strata to $bin. Unload Qwen4 in llama-swap if it is already loaded."

[positional-arguments]
prepare-strata-qwen4 *args:
    ./scripts/prepare-strata-qwen4.sh "$@"

clean-strata:
    git -C external/Strata clean -fdX -- build-q4-lite build-vision

sync-strata:
    cd external/Strata && (git apply --reverse ../../strata/strata.patch || git apply --check ../../strata/strata.patch) && git switch main && git pull --ff-only

# ==========================================
# llama.cpp
# ==========================================

build-llama:
    cd external/llama.cpp && cmake -B build {{cmake_flags}} && {{build_release}}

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
    cd external/ik_llama.cpp && cmake -B build {{cmake_flags}} && {{build_release}}

rebuild-ik:
    cd external/ik_llama.cpp && {{build_release}}

clean-ik:
    rm -rf external/ik_llama.cpp/build

sync-ik:
    cd external/ik_llama.cpp && git checkout main && git pull origin main

# ==========================================
# Ollama
# ==========================================

build-ollama:
    cd external/ollama && cmake -B build -DGGML_BLAS=ON -DGGML_NATIVE=ON -DCMAKE_CUDA_ARCHITECTURES="86" -DGGML_BLAS_VENDOR=OpenBLAS && {{build_release}} && go build .

rebuild-ollama:
    cd external/ollama && {{build_release}} && go build .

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
    echo "Installing ComfyUI dependencies..."
    cd external/ComfyUI
    
    # Ensure Manager is present before installing requirements
    if [ ! -d custom_nodes/comfyui-manager ]; then
        echo "Cloning ComfyUI Manager..."
        git clone https://github.com/ltdrdata/ComfyUI-Manager.git custom_nodes/comfyui-manager
    fi

    if [ ! -d .venv-comfyui ]; then uv venv .venv-comfyui -p 3.12; fi
    source .venv-comfyui/bin/activate
    uv pip install pip  # Ensure pip is installed for nodes that call it via subprocess
    uv pip install huggingface_hub  # Required for authenticated downloads
    uv pip install opencv-python-headless  # Avoid X11 dependencies and runtime reinstalls
    uv pip install torch torchvision torchaudio --extra-index-url https://download.pytorch.org/whl/cu128
    uv pip install --no-build-isolation sageattention  # Used by ComfyUI-WanVideoWrapper
    uv pip install -r requirements.txt
    uv pip install -r custom_nodes/comfyui-manager/requirements.txt
    echo "ComfyUI installation complete in .venv-comfyui."

# Login to Hugging Face (for downloading restricted models)
login-hf:
    @echo "Please paste your Hugging Face token when prompted."
    @source external/ComfyUI/.venv-comfyui/bin/activate && huggingface-cli login

# Start ComfyUI server
start-comfyui:
    @echo "Starting ComfyUI..."
    cd external/ComfyUI && source .venv-comfyui/bin/activate && python main.py --listen

# Update ComfyUI and Manager
sync-comfyui:
    #!/usr/bin/env bash
    set -e
    cd external/ComfyUI
    git checkout master && git pull origin master
    if [ -d custom_nodes/comfyui-manager ]; then
        echo "Updating ComfyUI Manager..."
        cd custom_nodes/comfyui-manager && git checkout main && git pull origin main
    else
        echo "Cloning ComfyUI Manager..."
        git clone https://github.com/ltdrdata/ComfyUI-Manager.git custom_nodes/comfyui-manager
    fi
