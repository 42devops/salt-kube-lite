#!/usr/bin/env bash
#
# Pack or unpack a self-contained air-gapped binary and Salt dist bundle with SHA256 verification.
#
# Usage:
#   scripts/offline-bundle.sh pack [--arch amd64|arm64] [--env prod|local] [--output FILE]
#   scripts/offline-bundle.sh unpack <bundle.tar.gz>

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

sha_cmd() {
  if command -v sha256sum >/dev/null 2>&1; then
    echo "sha256sum"
  else
    echo "shasum -a 256"
  fi
}

usage() {
  local rc="${1:-2}"
  if [ "${rc}" -eq 0 ]; then
    exec 3>&1
  else
    exec 3>&2
  fi
  cat <<'EOF' >&3
Usage:
  offline-bundle.sh pack [--arch amd64|arm64] [--env prod|local] [--output path.tar.gz]
  offline-bundle.sh unpack <path.tar.gz>
EOF
  exit "${rc}"
}

[ "$#" -ge 1 ] || usage
SUB="$1"
shift

case "${SUB}" in
  pack)
    ARCH=""
    ENV_NAME="prod"
    OUT=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --arch) ARCH="$2"; shift 2 ;;
        --env) ENV_NAME="$2"; shift 2 ;;
        --output) OUT="$2"; shift 2 ;;
        -h|--help) usage 0 ;;
        *) usage ;;
      esac
    done
    if [ -z "${ARCH}" ]; then
      case "$(uname -m)" in
        arm64|aarch64) ARCH="arm64" ;;
        *) ARCH="amd64" ;;
      esac
    fi
    OUT="${OUT:-${ROOT}/salt-kube-lite-offline-${ENV_NAME}-${ARCH}.tar.gz}"

    echo "=== Packing offline bundle (env=${ENV_NAME}, arch=${ARCH}) ==="
    (cd "${ROOT}" && make download ARCH="${ARCH}" && make all env="${ENV_NAME}" ARCH="${ARCH}")

    STAGE="$(mktemp -d)"
    trap 'rm -rf "${STAGE}"' EXIT
    mkdir -p "${STAGE}/bundle/scripts/binaries" "${STAGE}/bundle/dist"
    rsync -a "${ROOT}/scripts/binaries/" "${STAGE}/bundle/scripts/binaries/"
    rsync -a "${ROOT}/dist/" "${STAGE}/bundle/dist/"

    SHA="$(sha_cmd)"
    (cd "${STAGE}/bundle" && find scripts/binaries -type f | sort | xargs ${SHA} > SHA256SUMS)
    tar -czf "${OUT}" -C "${STAGE}" bundle
    echo "Offline bundle written to: ${OUT}"
    ${SHA} "${OUT}"
    ;;

  unpack)
    [ "$#" -eq 1 ] || usage
    ARCHIVE="$1"
    [ -f "${ARCHIVE}" ] || { echo "ERROR: Bundle not found: ${ARCHIVE}" >&2; exit 1; }

    STAGE="$(mktemp -d)"
    trap 'rm -rf "${STAGE}"' EXIT
    tar -xzf "${ARCHIVE}" -C "${STAGE}"

    [ -f "${STAGE}/bundle/SHA256SUMS" ] || { echo "ERROR: Missing SHA256SUMS in bundle" >&2; exit 1; }
    SHA="$(sha_cmd)"
    echo "=== Verifying bundle SHA256SUMS ==="
    (cd "${STAGE}/bundle" && ${SHA} -c SHA256SUMS)

    mkdir -p "${ROOT}/scripts/binaries" "${ROOT}/dist"
    rsync -a "${STAGE}/bundle/scripts/binaries/" "${ROOT}/scripts/binaries/"
    rsync -a "${STAGE}/bundle/dist/" "${ROOT}/dist/"
    echo "=== Unpacked verified binaries and dist into ${ROOT} ==="
    ;;

  -h|--help) usage 0 ;;
  *) usage ;;
esac
