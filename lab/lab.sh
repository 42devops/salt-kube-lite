#!/usr/bin/env bash
#
# Universal local bare-metal lab for salt-kube-lite (Docker or Podman).
# Supports 3-node converged (default) and 4-node 3-master HA topologies,
# Ubuntu 24.04 or Rocky Linux 9 nodes, interactive SSH, live 4th-node scale-out/in,
# online Secret encryption key rotation, and 3-master HA failover drills.
#
# Usage:
#   lab/lab.sh <command> [options]
#
# Environment variables:
#   ENGINE=auto|docker|podman      Container engine (default: auto)
#   LAB_OS=ubuntu24|rocky9         Node OS image (default: ubuntu24)
#   LAB_TOPO=converged|ha          Topology: 3-node converged or 4-node 3-master HA (default: converged)
#   LAB_FAST_SYNC=1|0              Bind-mount ./dist to primary /srv:ro (1, default) or test SSH rsync (0)
#   LAB_REBUILD=0|1                Force rebuilding the lab container image (default: 0)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_DIR="${ROOT}/.lab"
IMG_CACHE_DIR="${ROOT}/.cache/lab-images"
LAB_OS="${LAB_OS:-ubuntu24}"
LAB_TOPO="${LAB_TOPO:-converged}"
LAB_FAST_SYNC="${LAB_FAST_SYNC:-1}"
LAB_REBUILD="${LAB_REBUILD:-0}"
ENGINE_PREF="${ENGINE:-auto}"
ENV_NAME="lab"
NET="skl-lab-net"
IMAGE="salt-kube-lite-lab:${LAB_OS}"

ALL_POSSIBLE_NODES=(lab-salt lab-master01 lab-master02 lab-master03 lab-worker01 lab-worker02 lab-worker03)

if [ "${LAB_TOPO}" = "ha" ]; then
  NODES=(lab-master01 lab-master02 lab-master03 lab-worker01)
  PRIMARY_NODE="lab-master01"
  API_VIP="172.16.20.11"
else
  NODES=(lab-salt lab-worker01 lab-worker02)
  PRIMARY_NODE="lab-salt"
  API_VIP="172.16.20.10"
fi

ip_of() {
  case "$1" in
    lab-salt) echo 172.16.20.10 ;;
    lab-master01) echo 172.16.20.11 ;;
    lab-master02) echo 172.16.20.12 ;;
    lab-master03) echo 172.16.20.13 ;;
    lab-worker01) echo 172.16.20.21 ;;
    lab-worker02) echo 172.16.20.22 ;;
    lab-worker03) echo 172.16.20.23 ;;
    *) return 1 ;;
  esac
}

ssh_port_of() {
  case "$1" in
    lab-salt) echo 22210 ;;
    lab-master01) echo 22211 ;;
    lab-master02) echo 22212 ;;
    lab-master03) echo 22213 ;;
    lab-worker01) echo 22221 ;;
    lab-worker02) echo 22222 ;;
    lab-worker03) echo 22223 ;;
    *) return 1 ;;
  esac
}

roles_yaml_of() {
  case "$1" in
    lab-salt|lab-master01)
      printf '      - salt\n      - ca\n      - kube-master\n      - etcd\n' ;;
    lab-master02|lab-master03)
      printf '      - kube-master\n      - etcd\n' ;;
    lab-worker01|lab-worker02)
      if [ "${LAB_TOPO}" = "ha" ]; then
        printf '      - kube-minion\n'
      else
        printf '      - kube-minion\n      - etcd\n'
      fi ;;
    lab-worker03)
      printf '      - kube-minion\n' ;;
  esac
}

case "$(uname -m)" in
  arm64|aarch64) HOST_ARCH="arm64" ;;
  *) HOST_ARCH="amd64" ;;
esac

usage() {
  local rc="${1:-2}"
  if [ "${rc}" -eq 0 ]; then exec 3>&1; else exec 3>&2; fi
  cat <<'EOF' >&3
Usage:
  lab/lab.sh <command> [options]

Commands:
  up                      Build image and start fresh systemd + SSH nodes
  deploy                  Provision the lab via scripts/deploy-baremetal.sh (preflight through kubeconfig)
  day2                    Verify MOTD, sklite health/certs, etcd backup, and forced cert rotation
  e2e [--keep]            Run full up, deploy, day2, and automatic down teardown
  scale [--keep]          Run up, deploy, online encryption key rotation, live 4th-node add-node and remove-node
  ha-failover [--keep]    Boot 4-node 3-master HA lab, deploy, stop master01 apiserver, and verify worker failover
  ssh [node]              Open interactive SSH shell (default: lab-salt or lab-master01)
  exec <node> -- <cmd...> Run a command inside a lab container
  status                  Show container engine, running nodes, Salt ping, and kubectl nodes
  plan                    Dry-run preview (orch.kubernetes test=True)
  health                  Run Salt sklite.health across all lab nodes
  certs                   Run Salt sklite.certs across all lab nodes
  drift                   Run Salt sklite.drift across all lab nodes
  backup                  Run etcd backup and non-destructive restore drill
  rotate-certs            Run forced rolling certificate rotation
  rotate-encryption-key   Run online zero-downtime Secret encryption key rotation
  verify                  Run KTHW smoke test and production invariant checks
  down                    Remove lab containers, volumes, network, .lab/, and salt/pillar/lab

Environment:
  ENGINE=auto|docker|podman   Container engine (default: auto)
  LAB_OS=ubuntu24|rocky9      Node OS image (default: ubuntu24)
  LAB_TOPO=converged|ha       3-node converged or 4-node 3-master HA (default: converged)
  LAB_FAST_SYNC=1|0           Bind-mount ./dist to primary /srv:ro (1) or SSH rsync (0)
  LAB_REBUILD=0|1             Force container image rebuild (default: 0)
EOF
  exit "${rc}"
}

detect_engine() {
  local podman_bin=""
  if command -v podman >/dev/null 2>&1; then
    podman_bin="$(command -v podman)"
  elif [ -x /opt/podman/bin/podman ]; then
    podman_bin="/opt/podman/bin/podman"
  fi

  case "${ENGINE_PREF}" in
    podman)
      [ -n "${podman_bin}" ] || { echo "ERROR: podman not found." >&2; exit 1; }
      ENGINE_BIN="${podman_bin}"
      ENGINE_KIND="podman"
      ;;
    docker)
      command -v docker >/dev/null 2>&1 || { echo "ERROR: docker not found." >&2; exit 1; }
      ENGINE_BIN="$(command -v docker)"
      ENGINE_KIND="docker"
      ;;
    auto)
      if [ -n "${podman_bin}" ] && "${podman_bin}" info >/dev/null 2>&1; then
        ENGINE_BIN="${podman_bin}"
        ENGINE_KIND="podman"
      elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        ENGINE_BIN="$(command -v docker)"
        ENGINE_KIND="docker"
      else
        echo "ERROR: Neither a running Podman nor Docker daemon was found." >&2
        echo "Start Podman Machine, Docker Desktop, OrbStack, Colima, or Linux Docker/Podman and retry." >&2
        exit 1
      fi
      ;;
    *)
      echo "ERROR: Unknown ENGINE=${ENGINE_PREF}; use auto, podman, or docker." >&2
      exit 2
      ;;
  esac
}

ex() { "${ENGINE_BIN}" exec "$1" bash -c "$2"; }

py_yaml_exec() {
  if python3 -c "import yaml" 2>/dev/null; then
    python3 -B "$@"
  elif command -v uv >/dev/null 2>&1; then
    uv run --with pyyaml python3 -B "$@"
  else
    python3 -B "$@"
  fi
}

run_bm() {
  [ -f "${LAB_DIR}/inventory.yaml" ] || { echo "ERROR: Lab not started. Run 'make lab-up' first." >&2; exit 1; }
  local skip_sync="false"
  [ "${LAB_FAST_SYNC}" = "1" ] && skip_sync="true"
  SKIP_SYNC="${skip_sync}" \
  SSH_CONTROL_PATH="/tmp/skl-lab-ssh-%C" \
  SSH_KNOWN_HOSTS_FILE="${LAB_DIR}/known_hosts" \
  KUBECONFIG_OUT="${LAB_DIR}/admin.kubeconfig" \
    "${ROOT}/scripts/deploy-baremetal.sh" -i "${LAB_DIR}/inventory.yaml" "$@"
}

resolve_upstream_dns() {
  local seen="" ns f kw val
  for f in /run/systemd/resolve/resolv.conf /etc/resolv.conf; do
    [ -r "$f" ] || continue
    while read -r kw val _; do
      [ "${kw}" = "nameserver" ] || continue
      case "${val}" in
        127.*|::1|""|*:*) continue ;;
      esac
      case " ${seen} " in
        *" ${val} "*) continue ;;
      esac
      seen="${seen} ${val}"
    done < "$f"
  done
  for ns in 1.1.1.1 8.8.8.8; do
    case " ${seen} " in
      *" ${ns} "*) continue ;;
    esac
    seen="${seen} ${ns}"
  done
  printf '%s\n' ${seen} | head -n 3
}

start_one_node() {
  local n="$1"
  local pubkey="$2"
  local engine_flags=()
  if [ "${ENGINE_KIND}" = "podman" ]; then
    engine_flags=(--privileged --systemd=always --cgroupns=private --tmpfs /run --tmpfs /tmp)
  else
    local cg_ver
    cg_ver="$("${ENGINE_BIN}" info --format '{{.CgroupVersion}}' 2>/dev/null || echo 2)"
    if [ "${cg_ver}" = "1" ]; then
      engine_flags=(--privileged -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp -v /sys/fs/cgroup:/sys/fs/cgroup:ro)
    else
      engine_flags=(--privileged --cgroupns=private -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp)
    fi
  fi

  "${ENGINE_BIN}" volume create "skl-$n-containerd" >/dev/null
  local ports=(-p "127.0.0.1:$(ssh_port_of "$n"):22")
  local extra_vols=()
  if [ "$n" = "${PRIMARY_NODE}" ]; then
    ports+=(-p "127.0.0.1:16443:6443")
    if [ "${LAB_FAST_SYNC}" = "1" ]; then
      extra_vols+=(-v "${ROOT}/dist:/srv:ro")
    fi
  fi
  case "$n" in
    lab-worker*)
      extra_vols+=(-v "${IMG_CACHE_DIR}:/opt/lab-images:ro")
      ;;
  esac

  "${ENGINE_BIN}" run -d --name "$n" --hostname "$n" \
    --network "${NET}" --ip "$(ip_of "$n")" \
    "${ports[@]}" "${engine_flags[@]}" \
    -v "skl-$n-containerd:/var/lib/containerd" \
    "${extra_vols[@]}" \
    "${IMAGE}" >/dev/null

  local ssh_unit="ssh"
  [ "${LAB_OS}" = "rocky9" ] && ssh_unit="sshd"
  local ok=0
  for _ in $(seq 1 120); do
    if [ "$("${ENGINE_BIN}" inspect -f '{{.State.Running}}' "$n" 2>/dev/null || echo false)" != "true" ]; then
      echo "ERROR: Node $n exited prematurely during boot:" >&2
      "${ENGINE_BIN}" logs "$n" >&2 || true
      exit 1
    fi
    if ex "$n" "systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && systemctl is-active --quiet ${ssh_unit}"; then
      ok=1
      break
    fi
    sleep 0.25
  done
  [ "${ok}" -eq 1 ] || { echo "ERROR: Node $n failed to start systemd/${ssh_unit}." >&2; exit 1; }
  ex "$n" "if mountpoint -q /etc/hosts 2>/dev/null; then cp /etc/hosts /tmp/hosts.base && umount /etc/hosts && cp /tmp/hosts.base /etc/hosts && rm -f /tmp/hosts.base; fi"
  if [ "${ENGINE_KIND}" = "docker" ]; then
    # Docker containers default to rprivate root mounts and inject nameserver 127.0.0.11
    # on user-defined networks, which triggers CoreDNS's loop detector (CrashLoopBackOff).
    ex "$n" "mount --make-rshared /; [ -e /dev/kmsg ] || ln -s /dev/console /dev/kmsg"
    if ex "$n" "grep -qE '^nameserver[[:space:]]+127\.' /etc/resolv.conf 2>/dev/null"; then
      resolve_upstream_dns | sed 's/^/nameserver /' | "${ENGINE_BIN}" exec -i "$n" bash -c "
        if mountpoint -q /etc/resolv.conf 2>/dev/null; then umount /etc/resolv.conf 2>/dev/null || true; fi
        cat > /etc/resolv.conf
      "
    fi
  fi
  ex "$n" "install -d -m 0700 -o ops -g ops /home/ops/.ssh && printf '%s\n' '${pubkey}' > /home/ops/.ssh/authorized_keys && chown ops:ops /home/ops/.ssh/authorized_keys && chmod 0600 /home/ops/.ssh/authorized_keys"
  case "$n" in
    lab-worker*)
      ex "$n" "install -d -m 0755 /etc/systemd/system/containerd.service.d && cat > /etc/systemd/system/containerd.service.d/lab-image-cache.conf <<'EOD'
[Service]
ExecStartPost=-/bin/sh -c 'for i in 1 2 3 4 5; do [ -S /run/containerd/containerd.sock ] && break; sleep 0.2; done; for f in /opt/lab-images/*-${HOST_ARCH}.tar; do [ -f \"\$f\" ] && /usr/local/bin/ctr -n k8s.io images import --platform linux/${HOST_ARCH} \"\$f\" >/dev/null 2>&1 || true; done'
EOD"
      ;;
  esac
}

warm_lab_image_cache() {
  mkdir -p "${IMG_CACHE_DIR}"
  local coredns_tar="${IMG_CACHE_DIR}/coredns-v1.11.3-${HOST_ARCH}.tar"
  local nginx_tar="${IMG_CACHE_DIR}/nginx-1.27-alpine-${HOST_ARCH}.tar"
  local pause_tar="${IMG_CACHE_DIR}/pause-3.10-${HOST_ARCH}.tar"
  local n
  for n in "${NODES[@]}"; do
    case "$n" in
      lab-worker*)
        if [ ! -f "${coredns_tar}" ] && ex "$n" "/usr/local/bin/ctr -n k8s.io images ls -q | grep -qx 'registry.k8s.io/coredns/coredns:v1.11.3'"; then
          echo "=== [lab-cache] Caching coredns:v1.11.3 from ${n} -> ${coredns_tar} ==="
          "${ENGINE_BIN}" exec "$n" /usr/local/bin/ctr -n k8s.io images export --platform "linux/${HOST_ARCH}" - registry.k8s.io/coredns/coredns:v1.11.3 > "${coredns_tar}.tmp" \
            && mv -f "${coredns_tar}.tmp" "${coredns_tar}" || rm -f "${coredns_tar}.tmp"
        fi
        if [ ! -f "${nginx_tar}" ] && ex "$n" "/usr/local/bin/ctr -n k8s.io images ls -q | grep -qx 'docker.io/library/nginx:1.27-alpine'"; then
          echo "=== [lab-cache] Caching nginx:1.27-alpine from ${n} -> ${nginx_tar} ==="
          "${ENGINE_BIN}" exec "$n" /usr/local/bin/ctr -n k8s.io images export --platform "linux/${HOST_ARCH}" - docker.io/library/nginx:1.27-alpine > "${nginx_tar}.tmp" \
            && mv -f "${nginx_tar}.tmp" "${nginx_tar}" || rm -f "${nginx_tar}.tmp"
        fi
        if [ ! -f "${pause_tar}" ] && ex "$n" "/usr/local/bin/ctr -n k8s.io images ls -q | grep -qx 'registry.k8s.io/pause:3.10'"; then
          echo "=== [lab-cache] Caching pause:3.10 from ${n} -> ${pause_tar} ==="
          "${ENGINE_BIN}" exec "$n" /usr/local/bin/ctr -n k8s.io images export --platform "linux/${HOST_ARCH}" - registry.k8s.io/pause:3.10 > "${pause_tar}.tmp" \
            && mv -f "${pause_tar}.tmp" "${pause_tar}" || rm -f "${pause_tar}.tmp"
        fi
        ;;
    esac
  done
}

cmd_down() {
  detect_engine
  echo "=== [lab-down] Cleaning up lab containers, volumes, network, .lab/, and salt/pillar/${ENV_NAME} (${ENGINE_KIND}) ==="
  local sock
  for sock in /tmp/skl-lab-ssh-*; do
    [ -S "${sock}" ] && ssh -S "${sock}" -O exit dummy >/dev/null 2>&1 || true
  done
  rm -f /tmp/skl-lab-ssh-*
  local n
  for n in "${ALL_POSSIBLE_NODES[@]}"; do "${ENGINE_BIN}" rm -f "$n" >/dev/null 2>&1 || true; done
  for n in "${ALL_POSSIBLE_NODES[@]}"; do "${ENGINE_BIN}" volume rm -f "skl-$n-containerd" >/dev/null 2>&1 || true; done
  "${ENGINE_BIN}" network rm "${NET}" >/dev/null 2>&1 || true
  rm -rf "${LAB_DIR}" "${ROOT}/salt/pillar/${ENV_NAME}" "${ROOT}/dist/salt/${ENV_NAME}" "${ROOT}/dist/pillar/${ENV_NAME}"
}

cmd_up() {
  detect_engine
  local cfile="${ROOT}/lab/Containerfile.${LAB_OS}"
  [ -f "${cfile}" ] || { echo "ERROR: Unsupported LAB_OS=${LAB_OS} (missing ${cfile})." >&2; exit 1; }

  if [ "${ENGINE_KIND}" = "podman" ]; then
    "${ENGINE_BIN}" machine ssh "sudo modprobe -a overlay br_netfilter" >/dev/null 2>&1 || true
  fi

  if [ "${LAB_REBUILD}" = "1" ] || ! "${ENGINE_BIN}" image inspect "${IMAGE}" >/dev/null 2>&1; then
    echo "=== [lab-up] Building ${IMAGE} with ${ENGINE_KIND} (topo=${LAB_TOPO}) ==="
    "${ENGINE_BIN}" build -t "${IMAGE}" -f "${cfile}" "${ROOT}/lab"
  else
    echo "=== [lab-up] Using cached image ${IMAGE} (set LAB_REBUILD=1 to rebuild) ==="
  fi

  cmd_down
  mkdir -p "${LAB_DIR}" "${ROOT}/dist" "${IMG_CACHE_DIR}"
  ssh-keygen -t ed25519 -N "" -f "${LAB_DIR}/id_ed25519" -C "salt-kube-lite-lab" >/dev/null
  chmod 0600 "${LAB_DIR}/id_ed25519"
  local pubkey
  pubkey="$(cat "${LAB_DIR}/id_ed25519.pub")"

  "${ENGINE_BIN}" network create --subnet 172.16.20.0/24 "${NET}" >/dev/null

  echo "=== [lab-up] Starting ${#NODES[@]} fresh systemd + SSH nodes in parallel ==="
  local n pids=()
  for n in "${NODES[@]}"; do
    start_one_node "$n" "${pubkey}" &
    pids+=("$!")
  done
  local failed=0 pid
  for pid in "${pids[@]}"; do
    wait "${pid}" || failed=$((failed + 1))
  done
  [ "${failed}" -eq 0 ] || { echo "ERROR: ${failed} lab node(s) failed to boot." >&2; exit 1; }

  {
    cat <<EOF
env: ${ENV_NAME}
arch: ${HOST_ARCH}
salt_version: "3008"

ssh:
  user: ops
  port: 22
  key: ${LAB_DIR}/id_ed25519
  become: true

network:
  mine_subnet_cidr: 172.16.20.0/24
  api_vip: ${API_VIP}
  api_fqdn: lab-k8s.local
  apiserver_port: 6443
  lb_mode: local
  lb_port: 16443
  services_cidr: 10.96.0.0/16
  cluster_cidr: 10.200.0.0/16
  cni_plugin: bridge
  cilium_kpr: false
  kube_proxy_mode: iptables

ntp_servers:
  - 0.pool.ntp.org
  - 1.pool.ntp.org

etcd:
  backup_s3_uri: ""
  backup_retention_days: 7

private_registry: ""

nodes:
EOF
    for n in "${NODES[@]}"; do
      cat <<EOF
  - name: ${n}
    ip: $(ip_of "$n")
    ssh_host: 127.0.0.1
    ssh_port: $(ssh_port_of "$n")
    roles:
$(roles_yaml_of "$n")
EOF
    done
  } > "${LAB_DIR}/inventory.yaml"

  echo "=== [lab-up] ${#NODES[@]} fresh SSH-only nodes ready (${ENGINE_KIND}, OS=${LAB_OS}, topo=${LAB_TOPO}, arch=${HOST_ARCH}) ==="
  echo "  Inventory : ${LAB_DIR}/inventory.yaml"
  echo "  Next step : make lab-deploy   (or 'make lab-ssh' to inspect a node)"
}

cmd_deploy() {
  detect_engine
  echo "=== [lab-deploy] Step 1/7: preflight ==="
  run_bm preflight
  echo "=== [lab-deploy] Step 2/7: render ==="
  run_bm render
  echo "=== [lab-deploy] Step 3/7: bootstrap ==="
  run_bm bootstrap
  echo "=== [lab-deploy] Step 4/7: sync (rsync over SSH to /srv) ==="
  run_bm sync
  echo "=== [lab-deploy] Step 5/7: accept-keys + salt.master/minion convergence ==="
  run_bm accept-keys
  if [ "${LAB_SKIP_PLAN:-0}" != "1" ]; then
    echo "=== [lab-deploy] Step 6/7: dry-run plan (orch.kubernetes test=True) ==="
    run_bm plan >/dev/null
  else
    echo "=== [lab-deploy] Step 6/7: dry-run plan skipped (LAB_SKIP_PLAN=1) ==="
  fi
  echo "=== [lab-deploy] Step 7/7: orchestrate + verify + fetch-kubeconfig ==="
  run_bm orchestrate
  run_bm verify
  warm_lab_image_cache
  run_bm fetch-kubeconfig

  local mode
  case "$(uname -s)" in
    Darwin) mode="$(stat -f '%Lp' "${LAB_DIR}/admin.kubeconfig")" ;;
    *) mode="$(stat -c '%a' "${LAB_DIR}/admin.kubeconfig")" ;;
  esac
  [ "${mode}" = "600" ] || { echo "FAIL: kubeconfig mode is ${mode}, expected 600" >&2; exit 1; }
  grep -q "https://${API_VIP}:6443" "${LAB_DIR}/admin.kubeconfig" || {
    echo "FAIL: exported kubeconfig server URL was not rewritten to ${API_VIP}" >&2
    exit 1
  }
  grep -q 'certificate-authority-data:' "${LAB_DIR}/admin.kubeconfig" || {
    echo "FAIL: exported kubeconfig is not flattened" >&2
    exit 1
  }

  py_yaml_exec - "${LAB_DIR}/admin.kubeconfig" "${LAB_DIR}" <<'PY'
import base64, pathlib, sys, yaml
cfg = yaml.safe_load(pathlib.Path(sys.argv[1]).read_text())
out = pathlib.Path(sys.argv[2])
(out / "ca.crt").write_bytes(base64.b64decode(cfg["clusters"][0]["cluster"]["certificate-authority-data"]))
(out / "client.crt").write_bytes(base64.b64decode(cfg["users"][0]["user"]["client-certificate-data"]))
(out / "client.key").write_bytes(base64.b64decode(cfg["users"][0]["user"]["client-key-data"]))
PY
  curl --noproxy '*' -sS \
    --cacert "${LAB_DIR}/ca.crt" \
    --cert "${LAB_DIR}/client.crt" \
    --key "${LAB_DIR}/client.key" \
    https://127.0.0.1:16443/livez | grep -qx 'ok' || {
    echo "FAIL: mTLS kube-apiserver /livez check using exported kubeconfig failed" >&2
    exit 1
  }
  echo "PASS: Exported flattened kubeconfig (0600, api_vip rewritten) authenticated via mTLS to /livez OK"
}

cmd_day2() {
  detect_engine
  local expected_nodes="${#NODES[@]}"
  local expected_masters=1
  [ "${LAB_TOPO}" = "ha" ] && expected_masters=3

  echo "=== [lab-day2] Verifying enriched MOTD and Salt sklite.health / sklite.certs ==="
  ex "${PRIMARY_NODE}" "cat /etc/motd"
  ex "${PRIMARY_NODE}" "grep -q 'STATUS: READY' /etc/motd && grep -q 'Control(${expected_masters})' /etc/motd && grep -q 'Workers(2)' /etc/motd && grep -q 'sklite.health' /etc/motd"
  ex lab-worker01 "grep -q 'STATUS: READY' /etc/motd && grep -q 'Pod CIDR' /etc/motd && grep -q 'kube-apiserver-lb' /etc/motd"

  ex "${PRIMARY_NODE}" "salt '*' sklite.health --static --out=json" | py_yaml_exec -c "
import json, sys
data = json.load(sys.stdin)
assert len(data) == ${expected_nodes}, f'Expected ${expected_nodes} nodes, got {len(data)}: {data!r}'
for node, info in data.items():
    assert isinstance(info, dict) and info.get('healthy') is True, f'Node {node} unhealthy: {info!r}'
print('PASS: salt sklite.health reported healthy=True on all ${expected_nodes} nodes')
"
  ex "${PRIMARY_NODE}" "salt '*' sklite.certs --static --out=json" | py_yaml_exec -c "
import json, sys
data = json.load(sys.stdin)
assert len(data) == ${expected_nodes}, f'Expected ${expected_nodes} nodes, got {len(data)}: {data!r}'
for node, info in data.items():
    assert isinstance(info, dict) and info.get('status') == 'OK' and info.get('count', 0) >= 2 and info.get('min_days_left', 0) > 90, f'Cert audit failed on {node}: {info!r}'
print('PASS: salt sklite.certs reported status=OK on all ${expected_nodes} nodes')
"
  ex "${PRIMARY_NODE}" "salt '*' sklite.drift --static --out=json" | py_yaml_exec -c "
import json, sys
data = json.load(sys.stdin)
assert len(data) == ${expected_nodes}, f'Expected ${expected_nodes} nodes, got {len(data)}: {data!r}'
for node, info in data.items():
    assert isinstance(info, dict) and info.get('drifted') is False, f'Drift detected on {node}: {info!r}'
print('PASS: salt sklite.drift reported drifted=False on all ${expected_nodes} nodes')
"
  run_bm health >/dev/null
  run_bm certs >/dev/null
  run_bm drift >/dev/null

  echo "=== [lab-day2] Testing Day-2 etcd backup + forced certificate rotation over SSH ==="
  run_bm backup
  run_bm rotate-certs --force

  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 2"
  ex lab-worker01 "systemctl is-active --quiet kube-apiserver-lb kubelet kube-proxy"
  ex lab-worker02 "systemctl is-active --quiet kube-apiserver-lb kubelet kube-proxy"
  echo "PASS: Day-2 MOTD, sklite module, backup, and forced cert rotation verified over SSH"
}

cmd_scale_and_rotate_key() {
  detect_engine
  echo "=== [lab-scale] Phase 1: Online zero-downtime aesgcm Secret encryption key rotation ==="
  ex "${PRIMARY_NODE}" "set -euo pipefail
    KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl delete secret enc-rot-test --ignore-not-found=true >/dev/null
    KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl create secret generic enc-rot-test --from-literal=val=before-rotation
    set -a; . /etc/sysconfig/etcdctl; set +a
    etcdctl get /registry/secrets/default/enc-rot-test | grep -aq 'k8s:enc:aesgcm:v1:key1:'
    echo 'Pre-rotation secret verified under key1'
  "
  run_bm rotate-encryption-key
  ex "${PRIMARY_NODE}" "set -euo pipefail
    val=\$(KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get secret enc-rot-test -o jsonpath='{.data.val}' | base64 -d)
    [ \"\${val}\" = 'before-rotation' ]
    set -a; . /etc/sysconfig/etcdctl; set +a
    prefix=\$(etcdctl get /registry/secrets/default/enc-rot-test | grep -aoE 'k8s:enc:aesgcm:v1:key-[0-9TZ]+:' | head -n1)
    [ -n \"\${prefix}\" ]
    ! grep -q 'name: key1' /var/lib/kubernetes/encryption-config.yaml
    KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl delete secret enc-rot-test >/dev/null
    echo \"PASS: Secret re-encrypted under \${prefix} and old key1 retired\"
  "

  echo "=== [lab-scale] Phase 2: Live 4th-node scale-out (orch.add-node lab-worker03) ==="
  local pubkey
  pubkey="$(cat "${LAB_DIR}/id_ed25519.pub")"
  start_one_node "lab-worker03" "${pubkey}"

  cat >> "${LAB_DIR}/inventory.yaml" <<EOF

  - name: lab-worker03
    ip: $(ip_of lab-worker03)
    ssh_host: 127.0.0.1
    ssh_port: $(ssh_port_of lab-worker03)
    roles:
      - kube-minion
EOF

  run_bm add-node --node lab-worker03
  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 3"
  ex "${PRIMARY_NODE}" "grep -q 'Workers(3)' /etc/motd"
  ex lab-worker03 "grep -q 'STATUS: READY' /etc/motd && systemctl is-active --quiet kube-apiserver-lb kubelet kube-proxy"
  echo "PASS: lab-worker03 joined cluster (3/3 Ready workers, MOTD updated to Workers(3))"

  echo "=== [lab-scale] Phase 3: Safe node removal (orch.remove-node lab-worker03) ==="
  run_bm remove-node --node lab-worker03
  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 2"
  ex "${PRIMARY_NODE}" "! salt-key -l acc | grep -qx lab-worker03"
  ex "${PRIMARY_NODE}" "grep -q 'Workers(2)' /etc/motd"
  echo "PASS: lab-worker03 drained, stopped, removed from k8s & Salt keys, MOTD updated to Workers(2)"
}

cmd_ha_failover_verify() {
  detect_engine
  echo "=== [lab-ha] Verifying 3-master HA config and live apiserver failover ==="
  for m in lab-master01 lab-master02 lab-master03; do
    ex "$m" "grep -q -- '--apiserver-count=3' /etc/systemd/system/kube-apiserver.service"
  done
  ex lab-worker01 "grep -c '172.16.20.1[123]:6443 check' /etc/haproxy/kube-apiserver-lb.cfg | grep -qx 3"
  echo "PASS: --apiserver-count=3 on all 3 masters and 3 HAProxy backends in worker kube-apiserver-lb.cfg"

  echo "Stopping kube-apiserver on lab-master01 to simulate primary control-plane outage..."
  ex lab-master01 "systemctl stop kube-apiserver"
  sleep 2

  # Worker connects through local 127.0.0.1:16443 proxy; must fail over cleanly to master02/master03
  ex lab-worker01 "set -euo pipefail
    for i in 1 2 3 4 5; do
      curl -fsS --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubelet.crt --key /etc/pki/kubelet.key https://127.0.0.1:16443/livez | grep -qx ok
    done
    echo 'PASS: Worker L4 proxy served 5/5 requests cleanly with lab-master01 apiserver down'
  "
  ex lab-master02 "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 1"
  echo "PASS: Cluster remained fully operational via lab-master02/lab-master03 during master01 outage"

  ex lab-master01 "systemctl start kube-apiserver"
  local recovered=0
  for _ in $(seq 1 20); do
    if ex lab-master01 "curl -fsS --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubectl-client-cert.crt --key /etc/pki/kubectl-client-cert.key https://172.16.20.11:6443/livez | grep -qx ok"; then
      recovered=1
      break
    fi
    sleep 1
  done
  [ "${recovered}" -eq 1 ] || { echo "FAIL: lab-master01 kube-apiserver did not recover" >&2; exit 1; }
  echo "PASS: lab-master01 kube-apiserver recovered cleanly"
}

cmd_ssh() {
  local target="${1:-${PRIMARY_NODE}}"
  local port
  port="$(ssh_port_of "${target}")"
  [ -n "${port}" ] || { echo "ERROR: Unknown lab node '${target}'" >&2; exit 2; }
  [ -f "${LAB_DIR}/id_ed25519" ] || { echo "ERROR: Lab not started. Run 'make lab-up' first." >&2; exit 1; }
  exec ssh -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=${LAB_DIR}/known_hosts" \
    -i "${LAB_DIR}/id_ed25519" -p "${port}" "ops@127.0.0.1"
}

cmd_exec() {
  detect_engine
  [ "$#" -ge 3 ] && [ "$2" = "--" ] || { echo "Usage: lab/lab.sh exec <node> -- <cmd...>" >&2; exit 2; }
  local node="$1"
  shift 2
  "${ENGINE_BIN}" exec "${node}" "$@"
}

cmd_status() {
  detect_engine
  echo "=== Lab Status (engine=${ENGINE_KIND}, os=${LAB_OS}, topo=${LAB_TOPO}) ==="
  "${ENGINE_BIN}" ps -a --filter "name=lab-" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" || true
  if "${ENGINE_BIN}" ps --format '{{.Names}}' | grep -qx "${PRIMARY_NODE}"; then
    echo ""
    echo "--- Salt Ping ---"
    ex "${PRIMARY_NODE}" "salt -t 5 '*' test.ping 2>/dev/null || echo 'Salt master not bootstrapped yet'"
    echo ""
    echo "--- Kubernetes Nodes ---"
    ex "${PRIMARY_NODE}" "if [ -f /var/lib/kubernetes/admin.kubeconfig ]; then KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes -o wide; else echo 'Cluster not orchestrated yet'; fi"
  fi
}

dump_lab_diagnostics() {
  echo "=== [lab-diag] Capturing failure diagnostics before teardown ===" >&2
  "${ENGINE_BIN}" ps -a --filter "name=lab-" --format "table {{.Names}}\t{{.Status}}" >&2 || true
  if "${ENGINE_BIN}" ps --format '{{.Names}}' | grep -qx "${PRIMARY_NODE}"; then
    ex "${PRIMARY_NODE}" "if [ -f /var/lib/kubernetes/admin.kubeconfig ]; then
      export KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig
      echo '--- kubectl get nodes -o wide ---'
      kubectl get nodes -o wide || true
      echo '--- kubectl get pods -A -o wide ---'
      kubectl get pods -A -o wide || true
      echo '--- coredns logs ---'
      kubectl logs -n kube-system -l k8s-app=kube-dns --tail=30 --prefix=true || true
      echo '--- kube-system events ---'
      kubectl get events -n kube-system --sort-by=.lastTimestamp | tail -n 20 || true
    fi" >&2 || true
  fi
  local n
  for n in "${NODES[@]}"; do
    case "$n" in
      lab-worker*)
        if "${ENGINE_BIN}" ps --format '{{.Names}}' | grep -qx "$n"; then
          ex "$n" "echo '--- ${n} /etc/resolv.conf ---'; cat /etc/resolv.conf || true; echo '--- ${n} services ---'; systemctl is-active kubelet containerd kube-proxy kube-apiserver-lb || true; journalctl -u kubelet -n 20 --no-pager || true" >&2 || true
        fi
        ;;
    esac
  done
}

on_lab_exit() {
  local rc=$?
  if [ "${rc}" -ne 0 ]; then
    dump_lab_diagnostics || true
  fi
  if [ "${KEEP}" != "true" ]; then
    cmd_down || true
  fi
  exit "${rc}"
}

[ "$#" -ge 1 ] || usage
CMD="$1"
shift

KEEP="false"
for arg in "$@"; do
  [ "${arg}" = "--keep" ] && KEEP="true"
done

case "${CMD}" in
  -h|--help) usage 0 ;;
  up) cmd_up ;;
  deploy) cmd_deploy ;;
  day2) cmd_day2 ;;
  ssh) cmd_ssh "${1:-${PRIMARY_NODE}}" ;;
  exec) cmd_exec "$@" ;;
  status) cmd_status ;;
  down) cmd_down ;;
  plan|health|certs|drift|backup|verify|rotate-encryption-key) run_bm "${CMD}" "$@" ;;
  smoke) run_bm verify "$@" ;;
  rotate-certs) run_bm rotate-certs --force "$@" ;;
  e2e)
    trap on_lab_exit EXIT
    cmd_up
    cmd_deploy
    cmd_day2
    echo ""
    echo "================================================================"
    echo "ALL LAB E2E CHECKS PASSED (engine=${ENGINE_KIND}, os=${LAB_OS}, topo=${LAB_TOPO})!"
    echo "================================================================"
    ;;
  scale)
    trap on_lab_exit EXIT
    cmd_up
    LAB_SKIP_PLAN="${LAB_SKIP_PLAN:-1}" cmd_deploy
    cmd_scale_and_rotate_key
    echo ""
    echo "================================================================"
    echo "ALL LAB SCALE + ENCRYPTION KEY ROTATION CHECKS PASSED!"
    echo "================================================================"
    ;;
  ha-failover)
    if [ "${LAB_TOPO}" != "ha" ]; then
      exec env LAB_TOPO=ha "$0" ha-failover "$@"
    fi
    trap on_lab_exit EXIT
    cmd_up
    LAB_SKIP_PLAN="${LAB_SKIP_PLAN:-1}" cmd_deploy
    cmd_ha_failover_verify
    echo ""
    echo "================================================================"
    echo "ALL 3-MASTER HA FAILOVER CHECKS PASSED (engine=${ENGINE_KIND}, os=${LAB_OS})!"
    echo "================================================================"
    ;;
  *) echo "Unknown command: ${CMD}" >&2; usage ;;
esac
