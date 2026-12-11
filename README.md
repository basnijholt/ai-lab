# AI Lab Workspace

This repository serves as a **meta-workspace** for managing, building, and running various local AI tools and inference engines. It centralizes dependencies using [Nix](https://nixos.org/) and orchestrates tasks using [Just](https://github.com/casey/just).

The goal is to provide a reproducible, one-click setup for compiling high-performance inference backends (like `llama.cpp`) and running services (like TTS and ASR) without managing individual environments for each submodule.

## 📂 Included Projects

All external projects are managed as git submodules in the `external/` directory:

*   **[llama.cpp](https://github.com/ggerganov/llama.cpp):** Inference of LLaMA model in pure C/C++.
*   **[ik_llama.cpp](https://github.com/ikawrakow/ik_llama.cpp):** A fork of llama.cpp with optimizations.
*   **[Ollama](https://github.com/ollama/ollama):** Get up and running with large language models.
*   **[Kokoro-FastAPI](https://github.com/remsky/Kokoro-FastAPI):** A Dockerized/FastAPI wrapper for the Kokoro TTS model.
*   **[agent-cli](https://github.com/basnijholt/agent-cli):** CLI agent tool (used here for its `faster-whisper` ASR server).
*   **[ComfyUI](https://github.com/Comfy-Org/ComfyUI):** Node-based image and video generation.
*   **[Strata](https://github.com/Niko1221/Strata):** CUDA inference runtime for Qwen4 on `pc`.

## 🛠️ Prerequisites

*   **[Nix](https://nixos.org/download.html):** Required for the environment.
*   **[Direnv](https://direnv.net/)** (Recommended): Automatically loads the Nix environment when you enter the directory.
*   **Git:** To manage the repository and submodules.

## 🚀 Getting Started

1.  **Clone the repository:**
    ```bash
    git clone --recursive git@github.com:basnijholt/ai-lab.git
    cd ai-lab
    ```

2.  **Enter the environment:**
    If you have `direnv` installed:
    ```bash
    direnv allow
    ```
    Otherwise, drop into the Nix shell manually:
    ```bash
    nix-shell -I nixpkgs=flake:nixpkgs shell.nix
    ```
    *This provides `cmake`, `gcc`, `go`, `cuda`, `python`, `uv`, and `just` configured specifically for these projects.*

3.  **Build the llama.cpp variants and Ollama:**
    ```bash
    just build
    ```

## 🤖 Commands

The `justfile` defines all available commands.

### Global Operations
| Command | Alias | Description |
| :--- | :--- | :--- |
| `just build` | `just b` | Compiles `llama.cpp`, `ik_llama.cpp`, and `ollama` from scratch. |
| `just rebuild` | `just r` | Incrementally recompiles the llama.cpp variants and Ollama. |
| `just sync` | `just s` | Updates the six core submodules from their upstream remotes, leaving Strata untouched. |
| `just commit-submodules` | `just cs` | Commits submodule updates with an auto-generated message (only updated modules). |
| `just clean` | `just c` | Removes build artifacts for the llama.cpp variants and Ollama. |

### Running Services
| Command | Description |
| :--- | :--- |
| `just start-kokoro` | Starts the **Kokoro TTS** server (GPU accelerated). <br> *Automatically handles python venv and model downloads.* |
| `just start-faster-whisper` | Starts the **Faster Whisper** ASR server on port 8811 (CUDA, float16). |

`just start-faster-whisper` now runs `agent-cli server asr`. Use the OpenAI-compatible
`POST /v1/audio/transcriptions` endpoint and send `language` as a multipart form field
instead of the old script's `?language=` query parameter. The default JSON response
contains `text`; send `response_format=verbose_json` as a form field for the language
(detected when no hint is supplied), duration, and segment metadata.

### Individual Project Commands
You can also target specific projects:

*   **llama.cpp:** `build-llama`, `rebuild-llama`, `clean-llama`, `sync-llama`
*   **ik_llama.cpp:** `build-ik`, `rebuild-ik`, `clean-ik`, `sync-ik`
*   **Ollama:** `build-ollama`, `rebuild-ollama`, `clean-ollama`, `sync-ollama`
*   **Kokoro:** `sync-kokoro`
*   **Agent CLI:** `sync-agent-cli`
*   **ComfyUI:** `install-comfyui`, `start-comfyui`, `sync-comfyui`. Rerun `install-comfyui` after updating for dependency changes. Move any old `custom_nodes/comfyui-manager` checkout out of `custom_nodes` first; the launcher uses the integrated Manager.

Native builds default to four parallel jobs. Override with `just build_jobs=8 build` on a machine that can spare the cores.

### Strata

*   `git submodule update --init external/Strata`, then `just build-strata` to build the CUDA engine and vision encoder (dual RTX 3090, 262K context).
*   If a previous build applied the Strata patch, reverse it with `git -C external/Strata apply --reverse ../../strata/strata.patch` before `git pull`, then run `git submodule update external/Strata && just build-strata`.
*   `just deploy-strata` links the build and installs launchers at `/var/lib/strata/current`; the `dotfiles` NixOS config creates its parent. Keep the checkout in place and unload Qwen4 in `llama-swap` before reloading it.
*   `just prepare-strata-qwen4` prepares the cached Unsloth `UD-Q5_K_XL` model and fetches its pinned MTP weights. Pass `--help` for options.
*   `just prepare-strata-qwen4-uncensored` prepares the cached AtomicChat `AD-Q5_K_M` model for `strata-qwen4-uncensored-server`. It reuses the Unsloth model's verified MTP runtime when available. Use `--mtp-from DIR` to require a specific runtime.
*   `just sync-strata && just build-strata` updates and rebuilds Strata separately from `just sync`. Sync reverses the local patch only when fast-forwarding to upstream `main`; building re-applies `strata/strata.patch`.
*   `just clean-strata` removes the builds.

The `llama-swap` endpoint accepts only inline `data:` image URLs.

## ⚙️ Configuration

> [!NOTE]
> This setup is specifically tailored for a machine with **NVIDIA CUDA-compatible hardware**.

*   **Build Flags:** Configured in `justfile`. These include flags for CUDA support and hardware-specific architectures (e.g., targeting NVIDIA GPUs).
*   **Environment:** Defined in `shell.nix`. It ensures `LD_LIBRARY_PATH` includes necessary CUDA and C++ libraries for Python extensions.

## 🖥️ System Configuration

My complete NixOS configuration, which powers this setup, can be found in my [dotfiles](https://github.com/basnijholt/dotfiles).

## 📝 License

This meta-repository is for personal organization. Each submodule retains its own license.
