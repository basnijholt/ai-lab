#!/run/current-system/sw/bin/bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
strata="$repo/external/Strata"
patch="$repo/strata/strata.patch"

usage() { echo "Usage: ${0##*/} {build [jobs]|deploy|clean|sync}"; }
usage_error() { usage >&2; exit 2; }

require_strata_submodule() {
    [[ -e "$strata/.git" ]] || {
        echo "external/Strata is not initialized; run: git submodule update --init external/Strata" >&2
        exit 1
    }
}

build() {
    require_strata_submodule
    local jobs=${1:-4} cmd
    if [[ "${AI_LAB_NIX_SHELL:-}" != 1 ]]; then
        printf -v cmd '%q ' exec "$repo/scripts/strata.sh" build "$jobs"
        exec nix-shell -I nixpkgs=flake:nixpkgs "$repo/shell.nix" --run "$cmd"
    fi

    local -a strata_cuda_flags=(
        -DCMAKE_BUILD_TYPE=Release
        -DCMAKE_C_FLAGS=-march=znver2
        -DCMAKE_CXX_FLAGS=-march=znver2
        -DCMAKE_CUDA_FLAGS=-Xcompiler=-march=znver2
        -DCMAKE_CUDA_ARCHITECTURES=86-real
        -DCMAKE_CUDA_RUNTIME_LIBRARY=Shared
    )
    unset VIRTUAL_ENV
    cd -- "$strata"
    git apply --reverse --check "$patch" 2>/dev/null || git apply "$patch"
    nice -n 19 cmake -S engine -B build-q4-lite -G Ninja "${strata_cuda_flags[@]}" \
        -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF -DSTRATA_NATIVE_EXPERTS=ON \
        -DSTRATA_Q6K_EXPERTS=ON -DSTRATA_BUILD_INKLING=OFF -DSTRATA_GEOMETRY=q4_lite
    nice -n 19 cmake --build build-q4-lite --target strata -j "$jobs"
    install -m755 build-q4-lite/strata build-q4-lite/strata-qwen4-gguf
    nice -n 19 cmake -S terminal/tools/vision -B build-vision -G Ninja "${strata_cuda_flags[@]}" -DSTRATA_VISION_CUDA=ON
    nice -n 19 cmake --build build-vision --target strata-vision -j "$jobs"
    test -x .venv/bin/python || uv venv --python "$(command -v python3.12)" .venv
    uv pip install --python .venv/bin/python -r terminal/requirements.txt
}

install_server_launcher() {
    local launcher=$1 config=$2
    printf '#!/run/current-system/sw/bin/bash\nrepo=%q\nconfig=%q\n' "$repo" "$config" > "$launcher"
    cat >> "$launcher" <<'SH'
git -C "$repo/external/Strata" apply --reverse --check "$repo/strata/strata.patch" 2>/dev/null || { echo "Strata patch is not applied; run just build-strata." >&2; exit 1; }
export STRATA_INLINE_IMAGES_ONLY=1 STRATA_LOCK_CONFIG=1
printf -v cmd '%q ' exec "$repo/external/Strata/.venv/bin/python" "$repo/external/Strata/terminal/serve/server.py" --engine strata --config "$config" "$@"
exec nix-shell -I nixpkgs=flake:nixpkgs "$repo/shell.nix" --run "$cmd"
SH
    chmod +x -- "$launcher"
}

deploy() {
    require_strata_submodule
    local profile=/var/lib/strata/current parent bin artifact
    parent=$(dirname -- "$profile"); bin="$profile/bin"
    [[ -d "$parent" ]] || { echo "Missing $parent (dotfiles tmpfiles creates /var/lib/strata)." >&2; exit 1; }
    [[ ! -L "$profile" && ! -L "$bin" ]] || { echo "Refusing to replace a symlink at $profile or $bin." >&2; exit 1; }
    for artifact in build-q4-lite/strata-qwen4-gguf build-vision/bin/strata-vision .venv/bin/python; do
        [[ -x "$strata/$artifact" ]] || { echo "Missing $strata/$artifact; run just build-strata." >&2; exit 1; }
    done
    mkdir -p -- "$bin"
    ln -sfnT -- "$strata/build-q4-lite/strata-qwen4-gguf" "$bin/strata-qwen4-gguf"
    ln -sfnT -- "$strata/build-vision/bin/strata-vision" "$bin/strata-vision"
    printf '#!/run/current-system/sw/bin/bash\nexec %q "$@"\n' "$repo/scripts/prepare-strata-qwen4.sh" > "$bin/strata-prepare-qwen4"
    install_server_launcher "$bin/strata-qwen4-server" "$repo/strata/qwen4-35b-a3b.json"
    install_server_launcher "$bin/strata-qwen4-uncensored-server" "$repo/strata/qwen4-35b-a3b-uncensored.json"
    chmod +x -- "$bin/strata-prepare-qwen4"
    echo "Deployed Strata to $bin. Unload Qwen4 in llama-swap if it is already loaded."
}

clean() {
    require_strata_submodule
    git -C "$strata" clean -fdX -- build-q4-lite build-vision
}

matches_strata_patch() (
    # A reversible patch may still coexist with other edits. Compare the tracked
    # worktree to HEAD plus the patch without changing the real index.
    local tmp
    tmp=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    export GIT_INDEX_FILE="$tmp/index"
    git read-tree HEAD && git apply --cached "$patch" && git diff --quiet
)

sync() {
    require_strata_submodule
    cd -- "$strata"
    local head upstream patched=0
    git fetch origin main || return 1
    head=$(git rev-parse HEAD)
    upstream=$(git rev-parse refs/remotes/origin/main)
    if [[ "$head" == "$upstream" ]]; then
        echo "Strata is already up to date."
        return 0
    fi
    if ! git merge-base --is-ancestor "$head" "$upstream"; then
        echo "Cannot fast-forward Strata from HEAD to origin/main." >&2
        return 1
    fi
    if git show-ref --verify --quiet refs/heads/main &&
        ! git merge-base --is-ancestor refs/heads/main "$upstream"; then
        echo "Cannot fast-forward Strata's local main to origin/main." >&2
        return 1
    fi
    if ! git diff --cached --quiet --ita-visible-in-index; then
        echo "Cannot sync Strata with staged changes." >&2
        return 1
    fi
    if ! git diff --quiet; then
        if ! git apply --reverse --check "$patch" 2>/dev/null || ! matches_strata_patch; then
            echo "Cannot sync Strata with tracked changes other than strata/strata.patch." >&2
            return 1
        fi
        git apply --reverse "$patch"
        patched=1
    fi
    if git switch --no-overwrite-ignore -C main "$upstream"; then
        return 0
    fi
    # An untracked file or a linked worktree can still block the switch.
    if (( patched )) && [[ "$(git rev-parse HEAD)" == "$head" ]]; then
        git apply "$patch" || echo "Could not restore the Strata patch after the failed switch." >&2
    fi
    return 1
}

case "${1:-}" in
    build) (( $# <= 2 )) || usage_error; build "${@:2}" ;;
    deploy|clean|sync) (( $# == 1 )) || usage_error; "$1" ;;
    -h|--help) usage ;;
    *) usage_error ;;
esac
