#!/run/current-system/sw/bin/bash
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
turbo="$repo/external/glimmer-turbo"
turbo_sha=3e5dfe8808c09177b22c5d15e392531f2af3c576
llama_sha=e922afc6eaafefa3aafe1ef5a806643171b46841
default_image="local/glimmer-turbo:${turbo_sha:0:7}-sm86"
docker=(docker --host unix:///run/docker.sock)

usage() { echo "Usage: ${0##*/} {build|deploy [image]}"; }
usage_error() { usage >&2; exit 2; }
die() { printf 'Glimmer Turbo: %s\n' "$*" >&2; exit 1; }

build() {
    [[ -e "$turbo/.git" ]] || die "Run git submodule update --init external/glimmer-turbo first."
    # Archive the pinned patch, not the submodule worktree or the workspace.
    git -C "$turbo" archive --format=tar --add-file="$repo/glimmer-turbo/Dockerfile" \
        "$turbo_sha" patches/glimmer-turbo.patch |
        "${docker[@]}" build --platform linux/amd64 --tag "$default_image" -
}

deploy() (
    ref=${1-$default_image}
    parent=/var/lib/glimmer-turbo
    profile=$parent/current
    bin=$profile/bin
    launcher=$bin/glimmer-turbo
    (( EUID != 0 )) || die "Deploy as the llama-swap user, not root."
    [[ -d $parent && ! -L $parent && -O $parent ]] ||
        die "Expected $parent owned by the llama-swap user (created by dotfiles tmpfiles)."
    [[ ! -L $profile && ! -L $bin && ! -L $launcher ]] ||
        die "Refusing to install through a symlink in $profile."

    # Inspect the local image once so the ID and labels describe the same image.
    info=$("${docker[@]}" image inspect --format \
        '{{.Id}} {{.Os}}/{{.Architecture}} {{printf "%q" (index .Config.Labels "turbo.sha")}} {{printf "%q" (index .Config.Labels "llama.sha")}}' \
        -- "$ref") || die "Local image not found: $ref."
    id=${info%% *}
    [[ $id =~ ^sha256:[a-f0-9]{64}$ && $info == "$id linux/amd64 \"$turbo_sha\" \"$llama_sha\"" ]] ||
        die "Image $ref must be linux/amd64 and match both pinned source labels."

    umask 027
    mkdir -p -- "$bin"
    tmp=$(mktemp -- "$bin/.glimmer-turbo.XXXXXXXX")
    trap '[[ ! -e $tmp ]] || unlink -- "$tmp"' EXIT
    {
        printf '#!/run/current-system/sw/bin/bash\nset -euo pipefail\nimage=%s\n\n' "$id"
        cat -- "$repo/glimmer-turbo/launcher.sh"
    } > "$tmp"
    chmod 0750 -- "$tmp"
    mv -fT -- "$tmp" "$launcher"
    echo "Installed $launcher with $id. Unload Turbo in llama-swap if it is already loaded."
)

case "${1:-}" in
    build) (( $# == 1 )) || usage_error; build ;;
    deploy) (( $# <= 2 )) || usage_error; deploy "${@:2}" ;;
    -h|--help) usage ;;
    *) usage_error ;;
esac
