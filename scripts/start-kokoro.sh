#!/usr/bin/env bash
set -e

# Keep the environment in the workspace and use upstream's locked CUDA wheels.
cd "$(dirname "$0")/.."
repo="$PWD"
cd external/Kokoro-FastAPI
unset VIRTUAL_ENV
export UV_PROJECT_ENVIRONMENT="$repo/.venv-kokoro"
uv sync --frozen --extra gpu --no-dev --python "$(command -v python3.12)"
py="$UV_PROJECT_ENVIRONMENT/bin/python"

export USE_GPU=true
export MODEL_DIR="$PWD/api/src/models"
export VOICES_DIR="$PWD/api/src/voices/v1_0"
export WEB_PLAYER_PATH="$PWD/web"

"$py" docker/scripts/download_model.py --output "$MODEL_DIR/v1_0"
exec "$py" -m uvicorn api.src.main:app --host 0.0.0.0 --port 8880
