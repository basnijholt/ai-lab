#!/run/current-system/sw/bin/bash
set -euo pipefail
repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
if [[ "${AI_LAB_NIX_SHELL:-}" != 1 ]]; then
    printf -v cmd '%q ' exec "$repo/scripts/prepare-strata-qwen4.sh" "$@"
    exec nix-shell -I nixpkgs=flake:nixpkgs "$repo/shell.nix" --run "$cmd"
fi

hf= out= mtp_from= force=0 uncensored=0
usage() {
    echo "Usage: ${0##*/} [--uncensored] [--mtp-from DIR] [--force] [--hf-dir DIR] [--out-dir DIR]"
    echo "  --uncensored    Prepare AtomicChat AD-Q5_K_M instead of Unsloth UD-Q5_K_XL."
    echo "  --mtp-from DIR  Copy a verified Dec 7 MTP runtime instead of downloading it."
}
die() { echo "$*" >&2; exit 1; }
while (($#)); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --force) force=1; shift ;;
        --uncensored) uncensored=1; shift ;;
        --mtp-from) mtp_from=${2:?--mtp-from needs an mtp-rt directory}; shift 2 ;;
        --hf-dir) hf=${2:?--hf-dir needs a directory}; shift 2 ;;
        --out-dir) out=${2:?--out-dir needs a directory}; shift 2 ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
done
terminal="$repo/external/Strata/terminal"
py="$terminal/../.venv/bin/python"
[[ -x "$py" ]] || die 'Run just build-strata first.'
export PYTHONPATH="$terminal${PYTHONPATH:+:$PYTHONPATH}"
run() { local tool=$1; shift; "$py" "$terminal/tools/$tool" "$@"; }
complete() { local dir=$1 file; shift; for file; do [[ -f "$dir/$file" && -s "$dir/$file" ]] || return 1; done; }
base_out=/var/lib/strata/models/qwen4-35b-a3b
if ((uncensored)); then
    out=${out:-${base_out}-uncensored}
    cache=models--AtomicChat--Qwen4-35B-A3B-Uncensored-GGUF
    quant=AD-Q5_K_M
    stem=Qwen4-35B-A3B-Uncensored-$quant mmproj=mmproj-Qwen4-35B-A3B-BF16.gguf
else
    out=${out:-$base_out}
    cache=models--unsloth--Qwen4-35B-A3B-GGUF
    quant=UD-Q5_K_XL
    stem=$quant/Qwen4-35B-A3B-$quant mmproj=mmproj-BF16.gguf
fi
inputs=("$stem-00001-of-00002.gguf" "$stem-00002-of-00002.gguf" "$mmproj")
names=(source-trunk.gguf ple.gguf mmproj-BF16.gguf)
if [[ -z "$hf" ]]; then
    for d in "$HOME/.cache/huggingface/hub/$cache/snapshots/"*; do
        if complete "$d" "${inputs[@]}" && [[ -z "$hf" || "$d" -nt "$hf" ]]; then hf=$d; fi
    done
fi
[[ -n "$hf" ]] && complete "$hf" "${inputs[@]}" || die "No complete $quant snapshot; specify --hf-dir."
# Override Strata v0.2.28's Dec 5 qwen4_family.HF_REVISION until upstream bumps it.
# mtp_fetch.py --repo https://huggingface.co/.../resolve/<rev>/ fetches the 31 updated Dec 7 mtp.* tensors.
mtp_rev="e45bb9529f2e6c3f4c2c91984926a3e1619f296d"
mtp_files=(dense.bin dense.txt experts.bin experts.txt revision.txt)
mtp_rt_complete() {
    complete "$1" "${mtp_files[@]}" && [[ "$(cat -- "$1/revision.txt" 2>/dev/null)" == "$mtp_rev" ]]
}
verify_mtp_rt() (
    # A custom revision skips mtp_fetch.py's digest check; verify the pinned Dec 7 runtime.
    mtp_rt_complete "$1" && cd -- "$1" && sha256sum -c --strict <<'EOF'
5c081e3d658b60df8e83ace9aefa2c83dda746a35bb485d2d1b881edfe662e7e  dense.bin
db53b6db9698cf1eaa6ea325860137137fda35af351dfa9fa4e78b76ed45fa40  dense.txt
26b132ed7fb80fd1e1ce3234fdd5963ad2034a3dd9f31a156bc8c8aee1ec9a95  experts.bin
8765f26a2b1733859fac05904299c432a715c48b655ab78bb5e796bd071cb253  experts.txt
EOF
)
if [[ -n "$mtp_from" ]]; then
    verify_mtp_rt "$mtp_from" || die "Invalid --mtp-from runtime: $mtp_from (expected verified revision $mtp_rev)."
    mtp_from=$(realpath -- "$mtp_from")
fi
hf=$(realpath -- "$hf")
mkdir -p -- "$out"; cd -- "$out"
for i in "${!names[@]}"; do
    link=${names[i]} source=$(realpath -- "$hf/${inputs[i]}")
    [[ ! -e "$link" || -L "$link" ]] || die "Refusing to replace non-symlink $link"
    [[ ! -L "$link" || "$link" -ef "$source" || $force == 1 ]] || die "$link points to another snapshot; use --force."
done
tmp=$(mktemp -d .prepare-XXXXXXXX); trap 'rm -rf -- "$tmp"' EXIT
trunk=trunk40.gguf
if ((force)) || ! complete . "$trunk"; then
    trunk="$tmp/trunk40.gguf"
    run qwen4_split_gguf.py --gguf "$hf/${inputs[0]}" --out "$trunk"
fi
if [[ "$trunk" != trunk40.gguf ]] || ! complete pack dense.bin index.txt native_experts.txt conversions.json compat-bf16.json tokenizer/{vocab.json,chat_template.jinja,merges.txt,token_type.json,tokenizer.json} || [[ trunk40.gguf -nt pack/index.txt ]]; then
    run iq_pack.py --gguf "$PWD/$trunk" --out "$tmp/pack" --compat-bf16
    if [[ "$trunk" != trunk40.gguf ]]; then
        "$py" -c 'import json, sys; from pathlib import Path; p = Path(sys.argv[1]); data = json.loads(p.read_text(encoding="utf-8")); data["source"] = sys.argv[2]; p.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")' "$tmp/pack/compat-bf16.json" "$PWD/trunk40.gguf"
        mv -fT -- "$trunk" trunk40.gguf
    fi
    rm -rf -- pack
    mv -T -- "$tmp/pack" pack
fi
for i in "${!names[@]}"; do ln -sfnT -- "$(realpath -- "$hf/${inputs[i]}")" "${names[i]}"; done
if ((force)) || ! complete . expert-profile-40x256.bin; then
    "$py" -c 'from strata_control import qwen4_family as q; q.write_uniform_profile(q.GGUF_PROFILE_FILE)'
fi
if [[ -n "$mtp_from" ]] || ((force)) || ! mtp_rt_complete mtp-rt; then
    if [[ -z "$mtp_from" ]] && ((uncensored)) && verify_mtp_rt "$base_out/mtp-rt" >/dev/null 2>&1; then
        mtp_from="$base_out/mtp-rt"
    fi
    if [[ -n "$mtp_from" ]]; then
        mkdir -- "$tmp/mtp-rt"
        cp -- "${mtp_files[@]/#/"$mtp_from/"}" "$tmp/mtp-rt/"
    else
        mtp_repo=$("$py" -c 'from strata_control import qwen4_family as q; print(q.MTP_REPO)')
        # Let slow downloads finish: the temporary files are deleted on exit, so a later run cannot resume.
        STRATA_MTP_MAX_MIN="${STRATA_MTP_MAX_MIN:-0}" run mtp_fetch.py fetch \
            --repo "https://huggingface.co/$mtp_repo/resolve/$mtp_rev/" --out "$tmp/bf16"
        run mtp_pack.py --src "$tmp/bf16" --experts q8_0 --out "$tmp/mtp.gguf"
        run mtp_rt.py --gguf "$tmp/mtp.gguf" --out "$tmp/mtp-rt"
        printf '%s\n' "$mtp_rev" > "$tmp/mtp-rt/revision.txt"
    fi
    verify_mtp_rt "$tmp/mtp-rt" || die 'Staged MTP runtime failed verification.'
    rm -rf -- mtp-rt
    mv -T -- "$tmp/mtp-rt" mtp-rt
fi
