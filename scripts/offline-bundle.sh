#!/usr/bin/env bash
# Pack or unpack an air-gapped binary and Salt dist bundle with SHA256 verification.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHA="$(command -v sha256sum >/dev/null 2>&1 && echo "sha256sum" || echo "shasum -a 256")"

usage() {
  local rc="${1:-2}"
  [ "${rc}" -eq 0 ] && exec 3>&1 || exec 3>&2
  echo "Usage: offline-bundle.sh pack [--arch amd64|arm64] [--env prod|local] [--output path.tar.gz] | unpack <path.tar.gz>" >&3
  exit "${rc}"
}

[ "$#" -ge 1 ] || usage
SUB="$1"; shift
case "${SUB}" in
  pack)
    ARCH=""; ENV_NAME="prod"; OUT=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --arch) ARCH="$2"; shift 2 ;;
        --env) ENV_NAME="$2"; shift 2 ;;
        --output) OUT="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) usage ;;
      esac
    done
    case "${ARCH:-$(uname -m)}" in arm64|aarch64) ARCH="arm64" ;; *) ARCH="amd64" ;; esac
    OUT="${OUT:-${ROOT}/salt-kube-lite-offline-${ENV_NAME}-${ARCH}.tar.gz}"
    echo "=== Packing offline bundle (env=${ENV_NAME}, arch=${ARCH}) ==="
    (cd "${ROOT}" && make download ARCH="${ARCH}" && make all env="${ENV_NAME}" ARCH="${ARCH}")
    STAGE="$(mktemp -d)"; trap 'rm -rf "${STAGE}"' EXIT
    mkdir -p "${STAGE}/bundle/scripts/binaries" "${STAGE}/bundle/dist"
    rsync -a "${ROOT}/scripts/binaries/" "${STAGE}/bundle/scripts/binaries/"
    rsync -a "${ROOT}/dist/" "${STAGE}/bundle/dist/"
    (cd "${STAGE}/bundle" && find scripts/binaries -type f | sort | xargs ${SHA} > SHA256SUMS)
    tar -czf "${OUT}" -C "${STAGE}" bundle
    echo "Offline bundle written to: ${OUT}" && ${SHA} "${OUT}"
    ;;
  unpack)
    [ "$#" -eq 1 ] || usage
    [ -f "$1" ] || { echo "ERROR: Bundle not found: $1" >&2; exit 1; }
    STAGE="$(mktemp -d)"; trap 'rm -rf "${STAGE}"' EXIT
    tar -xzf "$1" -C "${STAGE}"
    [ -f "${STAGE}/bundle/SHA256SUMS" ] || { echo "ERROR: Missing SHA256SUMS" >&2; exit 1; }
    (cd "${STAGE}/bundle" && ${SHA} -c SHA256SUMS)
    mkdir -p "${ROOT}/scripts/binaries" "${ROOT}/dist"
    rsync -a "${STAGE}/bundle/scripts/binaries/" "${ROOT}/scripts/binaries/"
    rsync -a "${STAGE}/bundle/dist/" "${ROOT}/dist/"
    echo "=== Unpacked verified bundle into ${ROOT} ==="
    ;;
  -h|--help) usage 0 ;;
  *) usage ;;
esac
