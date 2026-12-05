#!/usr/bin/env bash
#
# Parallel binary downloader with SHA256 verification aligned with
# https://github.com/kelseyhightower/kubernetes-the-hard-way
#
# Usage:
#   ARCH=amd64 ./scripts/download.sh
#   ARCH=arm64 ./scripts/download.sh
#   DOWNLOAD_MONITORING=true ./scripts/download.sh

set -euo pipefail

DEFAULT_ARCH="$(uname -m)"
case "${DEFAULT_ARCH}" in
  x86_64|amd64) DEFAULT_ARCH="amd64" ;;
  aarch64|arm64) DEFAULT_ARCH="arm64" ;;
  *) DEFAULT_ARCH="amd64" ;;
esac

ARCH=${ARCH:-"${DEFAULT_ARCH}"}

# Component versions (GA stable releases)
KUBE_VERSION=${KUBE_VERSION:-"v1.32.3"}
ETCD_VERSION=${ETCD_VERSION:-"v3.5.36"}
CNI_PLUGINS_VERSION=${CNI_PLUGINS_VERSION:-"v1.6.2"}
CONTAINERD_VERSION=${CONTAINERD_VERSION:-"2.2.10"}
RUNC_VERSION=${RUNC_VERSION:-"v1.4.4"}
CRITOOLS_VERSION=${CRITOOLS_VERSION:-"v1.32.0"}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="${SCRIPT_DIR}/binaries"
mkdir -p "${BIN_DIR}"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

expected_sha256() {
  # Returns known SHA256 for default KTHW versions; empty when user overrides versions
  local key="$1"
  case "${key}" in
    "kubectl-v1.32.3-amd64") echo "ab209d0c5134b61486a0486585604a616a5bb2fc07df46d304b3c95817b2d79f" ;;
    "kubectl-v1.32.3-arm64") echo "6c2c91e760efbf3fa111a5f0b99ba8975fb1c58bb3974eca88b6134bcf3717e2" ;;
    "kube-apiserver-v1.32.3-amd64") echo "33c89dc68ab4a1949970294dd851fe6afec04f65931d01f9b280d16daab1d7d3" ;;
    "kube-apiserver-v1.32.3-arm64") echo "917263f987ce1261547708aa5c8e4e96308ed14f39beac1f1d27c93cbae50e29" ;;
    "kube-controller-manager-v1.32.3-amd64") echo "c1a61d8848660852968f96ced6dec12bc46e9c4be3bf5b9ecaf1f48635178c82" ;;
    "kube-controller-manager-v1.32.3-arm64") echo "e2e809a0c59a8f40debae5af3b0fb0995ea05e3de0e2706644fec7a082672ce2" ;;
    "kube-scheduler-v1.32.3-amd64") echo "74bab316b31d0732a7c89408dee6abe2fc7e07e51aa03ef56f44ac4a296122be" ;;
    "kube-scheduler-v1.32.3-arm64") echo "d8c083cd8710f67568bb19a7fa9aa8c3f9e7d49b1a9be6d2e30a7911035df24a" ;;
    "kube-proxy-v1.32.3-amd64") echo "c9e0149f71971512ab2eb8bf6d3adeb92a6421f28c825603f204f7d5eb4e1910" ;;
    "kube-proxy-v1.32.3-arm64") echo "f1a0cb1716b90cfa797dd648a2ab0b85595c6b9ceae754503c6757a8c21cc363" ;;
    "kubelet-v1.32.3-amd64") echo "024bb7faffa787c7717a2b37398a8c6df35694a8585a73074b052c3f4c4906ce" ;;
    "kubelet-v1.32.3-arm64") echo "5c3c98e6e0fa35d209595037e05022597954b8d764482417a9588e15218f0fe2" ;;
    "etcd-v3.5.36-amd64") echo "2733753e388c044b178290dd35fb1263f919254b882f602425848b8c13b54e6d" ;;
    "etcd-v3.5.36-arm64") echo "f1b93e5089b3f4b3e6d40b8377475e8ee675bbcc971de553daa9a79143441993" ;;
    "cni-plugins-v1.6.2-amd64") echo "b8e811578fb66023f90d2e238d80cec3bdfca4b44049af74c374d4fae0f9c090" ;;
    "cni-plugins-v1.6.2-arm64") echo "01e0e22acc7f7004e4588c1fe1871cc86d7ab562cd858e1761c4641d89ebfaa4" ;;
    "containerd-2.2.10-amd64") echo "5adda535e65393c4c24f88771ccc4604906d0b0128d448bf74b5336153753b1b" ;;
    "containerd-2.2.10-arm64") echo "ab5684fec80deee13cfe338b2d2d4c783f1405c10192666c4ed3464f67c0b64e" ;;
    "runc-v1.4.4-amd64") echo "378e4c545dee19f310bf470fae5b4d1362d740f3f10a5eb6f788ca392c4592de" ;;
    "runc-v1.4.4-arm64") echo "c8a884f3d884664feef2ad227d980f28963798b61c9351a1882b7a675393403f" ;;
    "crictl-v1.32.0-amd64") echo "f050b71d3a73a91a4e0990b90143ed04dcd100cc66f953736fcb6a2730e283c4" ;;
    "crictl-v1.32.0-arm64") echo "f2f4e20658b72d00897f41e4b57093c8080e2d800ee894a5f4351f31d1833e30" ;;
    *) echo "" ;;
  esac
}

fetch_artifact() {
  local name="$1"
  local url="$2"
  local dest="$3"
  local hash_key="$4"
  local executable="${5:-false}"

  local want
  want="$(expected_sha256 "${hash_key}")"

  if [ -f "${dest}" ]; then
    if [ -n "${want}" ]; then
      local got
      got="$(sha256_of "${dest}")"
      if [ "${got}" = "${want}" ]; then
        echo "  [cached] ${name}"
        return 0
      fi
      echo "  [re-download] ${name} checksum mismatch (got ${got})"
    else
      echo "  [cached] ${name}"
      return 0
    fi
  fi

  echo "  [fetch]  ${name} <- ${url}"
  curl -fsSL --retry 3 --retry-delay 2 "${url}" -o "${dest}.tmp"
  if [ -n "${want}" ]; then
    local got
    got="$(sha256_of "${dest}.tmp")"
    if [ "${got}" != "${want}" ]; then
      rm -f "${dest}.tmp"
      echo "ERROR: SHA256 mismatch for ${name}: expected ${want}, got ${got}" >&2
      return 1
    fi
  fi
  if [ "${executable}" = "true" ]; then
    chmod +x "${dest}.tmp"
  fi
  mv -f "${dest}.tmp" "${dest}"
  echo "  [ok]     ${name}"
}

echo "=== Preparing Kubernetes The Hard Way binaries (ARCH=${ARCH}) ==="

PIDS=()
spawn() {
  "$@" &
  PIDS+=("$!")
}

ETCD_ARCHIVE="etcd-${ETCD_VERSION}-linux-${ARCH}.tar.gz"
CNI_ARCHIVE="cni-plugins-linux-${ARCH}-${CNI_PLUGINS_VERSION}.tgz"
CONTAINERD_ARCHIVE="containerd-${CONTAINERD_VERSION}-linux-${ARCH}.tar.gz"
RUNC_BIN="runc.${ARCH}"
CRITOOLS_ARCHIVE="crictl-${CRITOOLS_VERSION}-linux-${ARCH}.tar.gz"

spawn fetch_artifact "etcd ${ETCD_VERSION}" \
  "https://github.com/etcd-io/etcd/releases/download/${ETCD_VERSION}/${ETCD_ARCHIVE}" \
  "${BIN_DIR}/${ETCD_ARCHIVE}" "etcd-${ETCD_VERSION}-${ARCH}" false

for bin in kube-apiserver kube-controller-manager kube-scheduler kubectl kube-proxy kubelet; do
  spawn fetch_artifact "${bin} ${KUBE_VERSION}" \
    "https://dl.k8s.io/${KUBE_VERSION}/bin/linux/${ARCH}/${bin}" \
    "${BIN_DIR}/${bin}" "${bin}-${KUBE_VERSION}-${ARCH}" true
done

spawn fetch_artifact "cni-plugins ${CNI_PLUGINS_VERSION}" \
  "https://github.com/containernetworking/plugins/releases/download/${CNI_PLUGINS_VERSION}/${CNI_ARCHIVE}" \
  "${BIN_DIR}/${CNI_ARCHIVE}" "cni-plugins-${CNI_PLUGINS_VERSION}-${ARCH}" false

spawn fetch_artifact "containerd v${CONTAINERD_VERSION}" \
  "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/${CONTAINERD_ARCHIVE}" \
  "${BIN_DIR}/${CONTAINERD_ARCHIVE}" "containerd-${CONTAINERD_VERSION}-${ARCH}" false

spawn fetch_artifact "runc ${RUNC_VERSION}" \
  "https://github.com/opencontainers/runc/releases/download/${RUNC_VERSION}/${RUNC_BIN}" \
  "${BIN_DIR}/${RUNC_BIN}" "runc-${RUNC_VERSION}-${ARCH}" true

spawn fetch_artifact "crictl ${CRITOOLS_VERSION}" \
  "https://github.com/kubernetes-sigs/cri-tools/releases/download/${CRITOOLS_VERSION}/${CRITOOLS_ARCHIVE}" \
  "${BIN_DIR}/${CRITOOLS_ARCHIVE}" "crictl-${CRITOOLS_VERSION}-${ARCH}" false

FAILED=0
for pid in "${PIDS[@]}"; do
  if ! wait "${pid}"; then
    FAILED=1
  fi
done

if [ "${FAILED}" -ne 0 ]; then
  echo "ERROR: One or more downloads failed." >&2
  exit 1
fi

echo "Done! All binaries verified in ${BIN_DIR} (ARCH=${ARCH})"
