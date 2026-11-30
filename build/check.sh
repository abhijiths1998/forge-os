#!/usr/bin/env bash
# build/check.sh: the checks every change must pass, run in the
# forge-os-check container (build/Check.Containerfile) so any distro works.
#   build/check.sh            everything below
#   build/check.sh shell      shellcheck
#   build/check.sh python     ruff, and the Python tests (tests/)
#   build/check.sh image      (re)build the container image
# Dart is checked with `flutter analyze` in each app (needs Flutter on the host).
set -euo pipefail
cd "$(dirname "$0")/.."
IMAGE=forge-os-check

image() { docker build -q -t "${IMAGE}" -f build/Check.Containerfile build >/dev/null; }
docker image inspect "${IMAGE}" >/dev/null 2>&1 || image

run() { docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -v "${PWD}:/src:ro" -w /src "${IMAGE}" bash -c "$1"; }

# Shell scripts: by shebang, wherever they live.
shell_files() {
    git ls-files -co --exclude-standard | while read -r f; do
        [[ -f "${f}" ]] || continue
        case "${f}" in *.sh) echo "${f}"; continue ;; esac
        head -c 40 "${f}" 2>/dev/null | grep -qE '^#!.*(ba)?sh' && echo "${f}"
    done
}
python_files() {
    git ls-files -co --exclude-standard | while read -r f; do
        [[ -f "${f}" ]] || continue
        case "${f}" in *.py) echo "${f}"; continue ;; esac
        head -c 40 "${f}" 2>/dev/null | grep -q '^#!.*python' && echo "${f}"
    done
}

check_shell() {
    echo "==> shellcheck"
    mapfile -t files < <(shell_files)
    run "shellcheck -x -S warning $(printf '%q ' "${files[@]}")"
}
check_python() {
    echo "==> ruff"
    mapfile -t files < <(python_files)
    run "ruff check --quiet --no-cache $(printf '%q ' "${files[@]}")"
    if [[ -d tests ]]; then
        echo "==> python tests"
        run "PYTHONDONTWRITEBYTECODE=1 python -m pytest -q -p no:cacheprovider tests"
    fi
}
case "${1:-all}" in
    shell) check_shell ;;
    python) check_python ;;
    image) image ;;
    all) check_shell; check_python; echo "==> all checks passed" ;;
    *) sed -n '2,10p' "$0"; exit 2 ;;
esac
