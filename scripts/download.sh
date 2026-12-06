#!/usr/bin/env bash
# Parallel binary downloader with SHA256 verification driven directly by versions.yaml.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_DIR="${ROOT}/scripts/binaries"
mkdir -p "${BIN_DIR}"

case "${ARCH:-$(uname -m)}" in
  arm64|aarch64) ARCH="arm64" ;;
  *) ARCH="amd64" ;;
esac

sha256_of() {
  command -v sha256sum >/dev/null 2>&1 && sha256sum "$1" | awk '{print $1}' || shasum -a 256 "$1" | awk '{print $1}'
}

py_yaml() {
  if python3 -c "import yaml" 2>/dev/null; then python3 -B "$@"; else uv run --with pyyaml python3 -B "$@"; fi
}

fetch_artifact() {
  local name="$1" url="$2" dest="$3" want="$4" exec_flag="$5" got
  if [ -f "${dest}" ]; then
    got="$(sha256_of "${dest}")"
    if [ -z "${want}" ] || [ "${got}" = "${want}" ]; then
      echo "  [cached] ${name}"; return 0
    fi
    echo "  [re-download] ${name} checksum mismatch (got ${got})"
  fi
  echo "  [fetch]  ${name} <- ${url}"
  curl -fsSL --retry 3 --retry-delay 2 "${url}" -o "${dest}.tmp"
  if [ -n "${want}" ]; then
    got="$(sha256_of "${dest}.tmp")"
    [ "${got}" = "${want}" ] || { rm -f "${dest}.tmp"; echo "ERROR: SHA256 mismatch for ${name}: expected ${want}, got ${got}" >&2; return 1; }
  fi
  [ "${exec_flag}" = "1" ] && chmod +x "${dest}.tmp"
  mv -f "${dest}.tmp" "${dest}"
  echo "  [ok]     ${name}"
}

echo "=== Preparing binaries from versions.yaml (ARCH=${ARCH}) ==="
PIDS=()
while IFS='|' read -r name url file sha exec_flag; do
  fetch_artifact "${name}" "${url}" "${BIN_DIR}/${file}" "${sha}" "${exec_flag}" &
  PIDS+=("$!")
done < <(py_yaml - "${ROOT}/versions.yaml" "${ARCH}" <<'PY'
import sys, yaml
v = yaml.safe_load(open(sys.argv[1]))
a = sys.argv[2]
kv, ev, cv, rv, crv, cnv = (
    v["kubernetes"]["version"], v["etcd"]["version"], str(v["containerd"]["version"]),
    v["runc"]["version"], v["crictl"]["version"], v["cni_plugins"]["version"],
)
rows = [
    (f"etcd {ev}", f"https://github.com/etcd-io/etcd/releases/download/{ev}/etcd-{ev}-linux-{a}.tar.gz", f"etcd-{ev}-linux-{a}.tar.gz", v["etcd"]["hashes"][a], "0"),
    (f"cni-plugins {cnv}", f"https://github.com/containernetworking/plugins/releases/download/{cnv}/cni-plugins-linux-{a}-{cnv}.tgz", f"cni-plugins-linux-{a}-{cnv}.tgz", v["cni_plugins"]["hashes"][a], "0"),
    (f"containerd v{cv}", f"https://github.com/containerd/containerd/releases/download/v{cv}/containerd-{cv}-linux-{a}.tar.gz", f"containerd-{cv}-linux-{a}.tar.gz", v["containerd"]["hashes"][a], "0"),
    (f"runc {rv}", f"https://github.com/opencontainers/runc/releases/download/{rv}/runc.{a}", f"runc.{a}", v["runc"]["hashes"][a], "1"),
    (f"crictl {crv}", f"https://github.com/kubernetes-sigs/cri-tools/releases/download/{crv}/crictl-{crv}-linux-{a}.tar.gz", f"crictl-{crv}-linux-{a}.tar.gz", v["crictl"]["hashes"][a], "0"),
]
for b, h in v["kubernetes"]["binaries"].items():
    rows.append((f"{b} {kv}", f"https://dl.k8s.io/{kv}/bin/linux/{a}/{b}", b, h[a], "1"))
for r in rows:
    print("|".join(r))
PY
)

FAILED=0
for pid in "${PIDS[@]}"; do wait "${pid}" || FAILED=1; done
[ "${FAILED}" -eq 0 ] || { echo "ERROR: One or more downloads failed." >&2; exit 1; }
echo "Done! All binaries verified in ${BIN_DIR} (ARCH=${ARCH})"
