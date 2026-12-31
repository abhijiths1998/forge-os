#!/usr/bin/env bash
# Build the Forge apps (every apps/*/PKGBUILD) and Forge's builds of other
# packages (every packages/*/PKGBUILD: Smithy, Forge's games) into the build
# container's local repo, so mkarchiso installs them like any other package
# (profile/pacman.conf lists that repo first).
#
# Runs inside the forge-os-builder container, as root, with the repo at
# /build (build/build.sh does this before mkarchiso). The toolchains come
# from the Containerfile. Each app is built from a copy, as an unprivileged
# user (makepkg refuses root), so the repo itself stays clean.
set -euo pipefail
shopt -s nullglob

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCAL_REPO=/var/cache/forge-os-local-repo

pkgbuilds=("${REPO_ROOT}"/apps/*/PKGBUILD "${REPO_ROOT}"/packages/*/PKGBUILD)
# "#held: <name> <why>" in the package list keeps an app out of the image.
for i in "${!pkgbuilds[@]}"; do
    app="$(basename "$(dirname "${pkgbuilds[i]}")")"
    if grep -q "^#held: ${app} " "${REPO_ROOT}/profile/packages.x86_64"; then
        unset "pkgbuilds[i]"
    fi
done
if [ ${#pkgbuilds[@]} -eq 0 ]; then
    echo "==> nothing to build"
    exit 0
fi

id builder >/dev/null 2>&1 || useradd -m builder
# flutter writes its own cache under the SDK (engine stamps, artifacts) on
# every run. flutter-bin 3.50 ships /opt/flutter as root:root, so builder
# couldn't; the container is throwaway, so builder takes the SDK over.
if command -v flutter >/dev/null; then
    chown -R builder: "$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")"
fi
work="$(mktemp -d)"
chown builder: "${work}"
trap 'rm -rf "${work}"' EXIT

# Hearth (packages/hearth) builds from de/, copied beside it.
if [ -d "${REPO_ROOT}/de" ]; then
    cp -r "${REPO_ROOT}/de" "${work}/de"
    rm -rf "${work}/de/target" "${work}/de"/*/build "${work}/de"/*/.dart_tool "${work}/de/packages/forge_bridge/.dart_tool"
    # Hearth ships the theme sync it runs.
    install -m755 "${REPO_ROOT}/profile/airootfs/usr/local/bin/forge-theme-sync" "${work}/de/session/bin/forge-theme-sync"
    chown -R builder: "${work}/de"
fi

# The apps are built where they are in the repo, under apps/, with what they use
# by relative path beside them: forge_ui (path: ../forge_ui), common/ (the
# renamed apps' old-data helper), what Hearth's shell takes from apps/, and,
# for Striker's core, de/ above (../../../de).
shared() {  # $1 = directory under apps/
    cp -r "${REPO_ROOT}/apps/$1" "${work}/apps/$1"
    rm -rf "${work}/apps/$1/.dart_tool" "${work}/apps/$1/build"
}
mkdir -p "${work}/apps"
for d in forge_ui common forge_widget_kit daymark; do shared "$d"; done
chown -R builder: "${work}/apps"
# The program groups, which Crucible's tests read where they are in the repo.
mkdir -p "${work}/packages"
cp -r "${REPO_ROOT}/packages/forge-groups" "${work}/packages/"
# The shared terminal palette vectors Drophammer's check() tests against
# (its test finds them by relative path in the repo, not in this copy).
vectors="${REPO_ROOT}/docs/terminal-palette-vectors.json"
[ -f "${vectors}" ] && install -m644 "${vectors}" "${work}/palette-vectors.json"
# The games' source, which packages/forge-games builds (it looks for ../games
# beside its copy).
if [ -d "${REPO_ROOT}/games" ]; then
    cp -r "${REPO_ROOT}/games" "${work}/games"
    chown -R builder: "${work}/games"
fi

# Everything built here must be in the ISO's package list too, or mkarchiso
# quietly leaves it out (forge-control once was).
missing=()
for pkgbuild in "${pkgbuilds[@]}"; do
    app="$(basename "$(dirname "${pkgbuild}")")"
    grep -qx "${app}" "${REPO_ROOT}/profile/packages.x86_64" || missing+=("${app}")
done
if [ ${#missing[@]} -gt 0 ]; then
    echo "==> not in profile/packages.x86_64: ${missing[*]}" >&2
    exit 1
fi

# What the updater of this image says it is (apps/rekindle/PKGBUILD).
version="$("${REPO_ROOT}/profile/airootfs/usr/local/bin/forge-os-release" --counts-as)"
for pkgbuild in "${pkgbuilds[@]}"; do
    app="$(basename "$(dirname "${pkgbuild}")")"
    # A published release's own packages, taken as they are (FORGE_PREBUILT: a
    # folder of them), so that the image holds what computers run.
    # "#iso-only: <name>" in the package list: never published, so built here.
    if [ -n "${FORGE_PREBUILT:-}" ] && ! grep -q "^#iso-only: ${app}\b" "${REPO_ROOT}/profile/packages.x86_64"; then
        published=("${FORGE_PREBUILT}/${app}"-[0-9]*.pkg.tar.zst)
        if [ ${#published[@]} -ne 1 ]; then
            echo "==> ${#published[@]} published packages of ${app} in ${FORGE_PREBUILT}" >&2
            exit 1
        fi
        echo "==> published: $(basename "${published[0]}")"
        cp "${published[0]}" "${LOCAL_REPO}/"
        continue
    fi
    echo "==> building ${app}"
    dir="${work}/${app}"
    [[ ${pkgbuild} != "${REPO_ROOT}"/apps/* ]] || dir="${work}/apps/${app}"
    rm -rf "${dir}"
    cp -r "$(dirname "${pkgbuild}")" "${dir}"
    rm -rf "${dir}/build" "${dir}/.dart_tool"
    chown -R builder: "${dir}"
    # The flutter-bin SDK is owned by another uid; git (which flutter runs)
    # refuses such repos unless they're marked safe.
    su builder -c "
        set -e
        export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
        export FLUTTER_SUPPRESS_ANALYTICS=true
        export FORGE_VERSION='${version}'
        export FORGE_PALETTE_VECTORS='${work}/palette-vectors.json'
        cd '${dir}'
        makepkg --noconfirm --nodeps --force
    "
    cp "${dir}"/*.pkg.tar.zst "${LOCAL_REPO}/"
done

repo-add "${LOCAL_REPO}/forge-os-local.db.tar.gz" "${LOCAL_REPO}"/*.pkg.tar.zst
