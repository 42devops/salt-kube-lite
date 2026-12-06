#!/usr/bin/env bash
# Universal Docker/Podman systemd + SSH lab for salt-kube-lite (converged or 3-master HA, Ubuntu 24.04 or Rocky 9).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAB_DIR="${ROOT}/.lab"
IMG_CACHE_DIR="${ROOT}/.cache/lab-images"
LAB_OS="${LAB_OS:-ubuntu24}"
LAB_TOPO="${LAB_TOPO:-converged}"
LAB_FAST_SYNC="${LAB_FAST_SYNC:-1}"
LAB_REBUILD="${LAB_REBUILD:-0}"
ENGINE_PREF="${ENGINE:-auto}"
ENV_NAME="lab" NET="skl-lab-net" IMAGE="salt-kube-lite-lab:${LAB_OS}"
ALL_POSSIBLE_NODES=(lab-salt lab-master01 lab-master02 lab-master03 lab-worker01 lab-worker02 lab-worker03)

if [ "${LAB_TOPO}" = "ha" ]; then
  NODES=(lab-master01 lab-master02 lab-master03 lab-worker01); PRIMARY_NODE="lab-master01"; API_VIP="172.16.20.11"
else
  NODES=(lab-salt lab-worker01 lab-worker02); PRIMARY_NODE="lab-salt"; API_VIP="172.16.20.10"
fi
case "$(uname -m)" in arm64|aarch64) HOST_ARCH="arm64" ;; *) HOST_ARCH="amd64" ;; esac

node_num() {
  case "$1" in lab-salt) echo 10;; lab-master01) echo 11;; lab-master02) echo 12;; lab-master03) echo 13;; lab-worker01) echo 21;; lab-worker02) echo 22;; lab-worker03) echo 23;; *) return 1;; esac
}
ip_of() { echo "172.16.20.$(node_num "$1")"; }
ssh_port_of() { echo "222$(node_num "$1")"; }
roles_yaml_of() {
  case "$1" in
    lab-salt|lab-master01) printf '      - salt\n      - ca\n      - kube-master\n      - etcd\n' ;;
    lab-master02|lab-master03) printf '      - kube-master\n      - etcd\n' ;;
    lab-worker01|lab-worker02) [ "${LAB_TOPO}" = "ha" ] && printf '      - kube-minion\n' || printf '      - kube-minion\n      - etcd\n' ;;
    lab-worker03) printf '      - kube-minion\n' ;;
  esac
}

usage() {
  local rc="${1:-2}"
  [ "${rc}" -eq 0 ] && exec 3>&1 || exec 3>&2
  cat <<'EOF' >&3
Usage: lab/lab.sh <command> [--keep]
Commands: up | deploy | day2 | e2e | scale | ha-failover | ssh [node] | exec <node> -- <cmd> | status | down
          plan | health | certs | drift | enforce | backup | rotate-certs | rotate-encryption-key | verify
Env: ENGINE=auto|docker|podman LAB_OS=ubuntu24|rocky9 LAB_TOPO=converged|ha LAB_FAST_SYNC=1|0 LAB_REBUILD=0|1
EOF
  exit "${rc}"
}

detect_engine() {
  local pbin=""; command -v podman >/dev/null 2>&1 && pbin="$(command -v podman)" || { [ -x /opt/podman/bin/podman ] && pbin="/opt/podman/bin/podman"; }
  case "${ENGINE_PREF}" in
    podman) [ -n "${pbin}" ] || { echo "ERROR: podman not found." >&2; exit 1; }; ENGINE_BIN="${pbin}"; ENGINE_KIND="podman" ;;
    docker) command -v docker >/dev/null 2>&1 || { echo "ERROR: docker not found." >&2; exit 1; }; ENGINE_BIN="$(command -v docker)"; ENGINE_KIND="docker" ;;
    auto)
      if [ -n "${pbin}" ] && "${pbin}" info >/dev/null 2>&1; then ENGINE_BIN="${pbin}"; ENGINE_KIND="podman"
      elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then ENGINE_BIN="$(command -v docker)"; ENGINE_KIND="docker"
      else echo "ERROR: No running Podman or Docker daemon found." >&2; exit 1; fi ;;
    *) echo "ERROR: Unknown ENGINE=${ENGINE_PREF}" >&2; exit 2 ;;
  esac
}

ex() { "${ENGINE_BIN}" exec "$1" bash -c "$2"; }
py_yaml() { python3 -c "import yaml" 2>/dev/null && python3 -B "$@" || uv run --with pyyaml python3 -B "$@"; }

run_bm() {
  [ -f "${LAB_DIR}/inventory.yaml" ] || { echo "ERROR: Lab not started. Run 'make lab-up' first." >&2; exit 1; }
  local skip="false"; [ "${LAB_FAST_SYNC}" = "1" ] && skip="true"
  SKIP_SYNC="${skip}" SSH_CONTROL_PATH="/tmp/skl-lab-ssh-%C" SSH_KNOWN_HOSTS_FILE="${LAB_DIR}/known_hosts" \
    KUBECONFIG_OUT="${LAB_DIR}/admin.kubeconfig" "${ROOT}/scripts/deploy-baremetal.sh" -i "${LAB_DIR}/inventory.yaml" "$@"
}

resolve_upstream_dns() {
  local seen="" ns f kw val
  for f in /run/systemd/resolve/resolv.conf /etc/resolv.conf; do
    [ -r "$f" ] || continue
    while read -r kw val _; do
      [ "${kw}" = "nameserver" ] || continue
      case "${val}" in 127.*|::1|""|*:*) continue ;; esac
      case " ${seen} " in *" ${val} "*) continue ;; esac
      seen="${seen} ${val}"
    done < "$f"
  done
  for ns in 1.1.1.1 8.8.8.8; do case " ${seen} " in *" ${ns} "*) continue ;; esac; seen="${seen} ${ns}"; done
  printf '%s\n' ${seen} | head -n 3
}

start_one_node() {
  local n="$1" pubkey="$2" flags=() vols=()
  local ports=(-p "127.0.0.1:$(ssh_port_of "$n"):22")
  if [ "${ENGINE_KIND}" = "podman" ]; then
    flags=(--privileged --systemd=always --cgroupns=private --tmpfs /run --tmpfs /tmp)
  else
    local cg="$("${ENGINE_BIN}" info --format '{{.CgroupVersion}}' 2>/dev/null || echo 2)"
    [ "${cg}" = "1" ] && flags=(--privileged -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp -v /sys/fs/cgroup:/sys/fs/cgroup:ro) \
      || flags=(--privileged --cgroupns=private -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp)
  fi
  "${ENGINE_BIN}" volume create "skl-$n-containerd" >/dev/null
  if [ "$n" = "${PRIMARY_NODE}" ]; then
    ports+=(-p "127.0.0.1:16443:6443")
    [ "${LAB_FAST_SYNC}" = "1" ] && vols+=(-v "${ROOT}/dist:/srv:ro")
  fi
  [[ "$n" == lab-worker* ]] && vols+=(-v "${IMG_CACHE_DIR}:/opt/lab-images:ro")

  "${ENGINE_BIN}" run -d --name "$n" --hostname "$n" --network "${NET}" --ip "$(ip_of "$n")" \
    "${ports[@]}" "${flags[@]}" -v "skl-$n-containerd:/var/lib/containerd" "${vols[@]}" "${IMAGE}" >/dev/null

  local ssh_unit="ssh" ok=0; [ "${LAB_OS}" = "rocky9" ] && ssh_unit="sshd"
  for _ in $(seq 1 120); do
    [ "$("${ENGINE_BIN}" inspect -f '{{.State.Running}}' "$n" 2>/dev/null || echo false)" = "true" ] || { "${ENGINE_BIN}" logs "$n" >&2 || true; exit 1; }
    ex "$n" "systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && systemctl is-active --quiet ${ssh_unit}" && { ok=1; break; }
    sleep 0.25
  done
  [ "${ok}" -eq 1 ] || { echo "ERROR: Node $n failed to boot systemd/${ssh_unit}." >&2; exit 1; }

  ex "$n" "if mountpoint -q /etc/hosts 2>/dev/null; then cp /etc/hosts /tmp/hosts.base && umount /etc/hosts && cp /tmp/hosts.base /etc/hosts && rm -f /tmp/hosts.base; fi"
  if [ "${ENGINE_KIND}" = "docker" ]; then
    ex "$n" "mount --make-rshared /; [ -e /dev/kmsg ] || ln -s /dev/console /dev/kmsg"
    if ex "$n" "grep -qE '^nameserver[[:space:]]+127\.' /etc/resolv.conf 2>/dev/null"; then
      resolve_upstream_dns | sed 's/^/nameserver /' | "${ENGINE_BIN}" exec -i "$n" bash -c "mountpoint -q /etc/resolv.conf 2>/dev/null && umount /etc/resolv.conf 2>/dev/null || true; cat > /etc/resolv.conf"
    fi
  fi
  ex "$n" "install -d -m 0700 -o ops -g ops /home/ops/.ssh && printf '%s\n' '${pubkey}' > /home/ops/.ssh/authorized_keys && chown ops:ops /home/ops/.ssh/authorized_keys && chmod 0600 /home/ops/.ssh/authorized_keys"
  if [[ "$n" == lab-worker* ]]; then
    ex "$n" "install -d -m 0755 /etc/systemd/system/containerd.service.d && cat > /etc/systemd/system/containerd.service.d/lab-image-cache.conf <<'EOD'
[Service]
ExecStartPost=-/bin/sh -c 'for i in 1 2 3 4 5; do [ -S /run/containerd/containerd.sock ] && break; sleep 0.2; done; for f in /opt/lab-images/*-${HOST_ARCH}.tar; do [ -f \"\$f\" ] && /usr/local/bin/ctr -n k8s.io images import --platform linux/${HOST_ARCH} \"\$f\" >/dev/null 2>&1 || true; done'
EOD"
  fi
}

warm_lab_image_cache() {
  mkdir -p "${IMG_CACHE_DIR}"
  local n img tar
  for n in "${NODES[@]}"; do
    [[ "$n" == lab-worker* ]] || continue
    for pair in "registry.k8s.io/coredns/coredns:v1.11.3|coredns-v1.11.3" "docker.io/library/nginx:1.27-alpine|nginx-1.27-alpine" "registry.k8s.io/pause:3.10|pause-3.10"; do
      IFS='|' read -r img tar <<< "${pair}"
      local out="${IMG_CACHE_DIR}/${tar}-${HOST_ARCH}.tar"
      if [ ! -f "${out}" ] && ex "$n" "/usr/local/bin/ctr -n k8s.io images ls -q | grep -qx '${img}'"; then
        "${ENGINE_BIN}" exec "$n" /usr/local/bin/ctr -n k8s.io images export --platform "linux/${HOST_ARCH}" - "${img}" > "${out}.tmp" && mv -f "${out}.tmp" "${out}" || rm -f "${out}.tmp"
      fi
    done
  done
}

cmd_down() {
  detect_engine
  local s n
  for s in /tmp/skl-lab-ssh-*; do [ -S "$s" ] && ssh -S "$s" -O exit dummy >/dev/null 2>&1 || true; done
  rm -f /tmp/skl-lab-ssh-*
  for n in "${ALL_POSSIBLE_NODES[@]}"; do "${ENGINE_BIN}" rm -f "$n" >/dev/null 2>&1 || true; "${ENGINE_BIN}" volume rm -f "skl-$n-containerd" >/dev/null 2>&1 || true; done
  "${ENGINE_BIN}" network rm "${NET}" >/dev/null 2>&1 || true
  rm -rf "${LAB_DIR}" "${ROOT}/salt/pillar/${ENV_NAME}" "${ROOT}/dist/salt/${ENV_NAME}" "${ROOT}/dist/pillar/${ENV_NAME}"
}

cmd_up() {
  detect_engine
  local cfile="${ROOT}/lab/Containerfile.${LAB_OS}"
  [ -f "${cfile}" ] || { echo "ERROR: Missing ${cfile}" >&2; exit 1; }
  [ "${ENGINE_KIND}" = "podman" ] && "${ENGINE_BIN}" machine ssh "sudo modprobe -a overlay br_netfilter" >/dev/null 2>&1 || true
  if [ "${LAB_REBUILD}" = "1" ] || ! "${ENGINE_BIN}" image inspect "${IMAGE}" >/dev/null 2>&1; then
    "${ENGINE_BIN}" build -t "${IMAGE}" -f "${cfile}" "${ROOT}/lab"
  fi
  cmd_down
  mkdir -p "${LAB_DIR}" "${ROOT}/dist" "${IMG_CACHE_DIR}"
  ssh-keygen -t ed25519 -N "" -f "${LAB_DIR}/id_ed25519" -C "salt-kube-lite-lab" >/dev/null
  chmod 0600 "${LAB_DIR}/id_ed25519"
  local pubkey n pids=() failed=0 pid; pubkey="$(cat "${LAB_DIR}/id_ed25519.pub")"
  "${ENGINE_BIN}" network create --subnet 172.16.20.0/24 "${NET}" >/dev/null
  for n in "${NODES[@]}"; do start_one_node "$n" "${pubkey}" & pids+=("$!"); done
  for pid in "${pids[@]}"; do wait "${pid}" || failed=$((failed + 1)); done
  [ "${failed}" -eq 0 ] || { echo "ERROR: ${failed} node(s) failed to boot." >&2; exit 1; }

  {
    cat <<EOF
env: ${ENV_NAME}
arch: ${HOST_ARCH}
salt_version: "3008"
ssh: {user: ops, port: 22, key: ${LAB_DIR}/id_ed25519, become: true}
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
ntp_servers: [0.pool.ntp.org, 1.pool.ntp.org]
etcd: {backup_s3_uri: "", backup_retention_days: 7}
private_registry: ""
nodes:
EOF
    for n in "${NODES[@]}"; do
      printf '  - name: %s\n    ip: %s\n    ssh_host: 127.0.0.1\n    ssh_port: %s\n    roles:\n%s\n' "$n" "$(ip_of "$n")" "$(ssh_port_of "$n")" "$(roles_yaml_of "$n")"
    done
  } > "${LAB_DIR}/inventory.yaml"
  echo "=== [lab-up] ${#NODES[@]} nodes ready (${ENGINE_KIND}, OS=${LAB_OS}, topo=${LAB_TOPO}, arch=${HOST_ARCH}) ==="
}

cmd_deploy() {
  detect_engine
  run_bm preflight; run_bm render; run_bm bootstrap; run_bm sync; run_bm accept-keys
  [ "${LAB_SKIP_PLAN:-0}" != "1" ] && run_bm plan >/dev/null
  run_bm orchestrate; run_bm verify; warm_lab_image_cache; run_bm fetch-kubeconfig

  local mode; case "$(uname -s)" in Darwin) mode="$(stat -f '%Lp' "${LAB_DIR}/admin.kubeconfig")" ;; *) mode="$(stat -c '%a' "${LAB_DIR}/admin.kubeconfig")" ;; esac
  [ "${mode}" = "600" ] || { echo "FAIL: kubeconfig mode is ${mode}, expected 600" >&2; exit 1; }
  grep -q "https://${API_VIP}:6443" "${LAB_DIR}/admin.kubeconfig" && grep -q 'certificate-authority-data:' "${LAB_DIR}/admin.kubeconfig"
  py_yaml - "${LAB_DIR}/admin.kubeconfig" "${LAB_DIR}" <<'PY'
import base64, pathlib, sys, yaml
c = yaml.safe_load(pathlib.Path(sys.argv[1]).read_text()); out = pathlib.Path(sys.argv[2])
(out / "ca.crt").write_bytes(base64.b64decode(c["clusters"][0]["cluster"]["certificate-authority-data"]))
(out / "client.crt").write_bytes(base64.b64decode(c["users"][0]["user"]["client-certificate-data"]))
(out / "client.key").write_bytes(base64.b64decode(c["users"][0]["user"]["client-key-data"]))
PY
  curl --noproxy '*' -fsS --cacert "${LAB_DIR}/ca.crt" --cert "${LAB_DIR}/client.crt" --key "${LAB_DIR}/client.key" https://127.0.0.1:16443/livez | grep -qx 'ok'
  echo "PASS: Exported kubeconfig (0600, api_vip) verified via mTLS /livez"
}

cmd_day2() {
  detect_engine
  local n="${#NODES[@]}" m=1; [ "${LAB_TOPO}" = "ha" ] && m=3
  ex "${PRIMARY_NODE}" "grep -q 'STATUS: READY' /etc/motd && grep -q 'Control(${m})' /etc/motd && grep -q 'Workers(2)' /etc/motd && grep -q 'sklite.health' /etc/motd"
  ex lab-worker01 "grep -q 'STATUS: READY' /etc/motd && grep -q 'Pod CIDR' /etc/motd && grep -q 'kube-apiserver-lb' /etc/motd"
  ex "${PRIMARY_NODE}" "salt '*' sklite.health --static --out=json" | py_yaml -c "import json,sys; d=json.load(sys.stdin); assert len(d)==${n} and all(v.get('healthy') is True for v in d.values()), d; print('PASS: sklite.health OK')"
  ex "${PRIMARY_NODE}" "salt '*' sklite.certs --static --out=json" | py_yaml -c "import json,sys; d=json.load(sys.stdin); assert len(d)==${n} and all(v.get('status')=='OK' and v.get('min_days_left',0)>90 for v in d.values()), d; print('PASS: sklite.certs OK')"
  ex "${PRIMARY_NODE}" "salt '*' sklite.drift --static --out=json" | py_yaml -c "import json,sys; d=json.load(sys.stdin); assert len(d)==${n} and all(v.get('drifted') is False for v in d.values()), d; print('PASS: sklite.drift OK')"
  ex "${PRIMARY_NODE}" "salt '*' sklite.enforce mode=full test=True --static --out=json" | py_yaml -c "import json,sys; d=json.load(sys.stdin); assert len(d)==${n} and all(v.get('skipped') is False and v.get('drifted') is False and v.get('failed_count')==0 for v in d.values()), d; print('PASS: highstate baseline clean (0 drift)')"
  # Verify continuous enforcement: safe-tier self-heal, orchestration lock guardrail, and Tier-3 serialized orch.enforce
  ex lab-worker01 "echo '# DRIFT_MARKER' >> /etc/motd && sed -i '/#-- start Salt managed hosts/a # DRIFT_MARKER' /etc/hosts"
  ex "${PRIMARY_NODE}" "salt 'lab-worker01' sklite.enforce mode=safe test=True --static --out=json" | py_yaml -c "import json,sys; v=json.load(sys.stdin)['lab-worker01']; assert v['drifted'] is True and v['changed_count']>=1, v; print('PASS: safe-tier drift detected')"
  ex "${PRIMARY_NODE}" "salt 'lab-worker01' grains.setval update_in_progress true >/dev/null && salt 'lab-worker01' sklite.enforce mode=safe --static --out=json" | py_yaml -c "import json,sys; v=json.load(sys.stdin)['lab-worker01']; assert v['skipped'] is True, v; print('PASS: orchestration lock skipped autonomous enforce')"
  ex "${PRIMARY_NODE}" "salt 'lab-worker01' grains.delval update_in_progress destructive=True >/dev/null && salt 'lab-worker01' sklite.enforce mode=safe --static --out=json" | py_yaml -c "import json,sys; v=json.load(sys.stdin)['lab-worker01']; assert v['skipped'] is False and v['failed_count']==0 and v['changed_count']>=1, v; print('PASS: safe-tier self-healed drift')"
  ex lab-worker01 "! grep -q DRIFT_MARKER /etc/motd && ! grep -q DRIFT_MARKER /etc/hosts"
  ex lab-worker02 "echo '# HAPROXY_DRIFT' >> /etc/haproxy/kube-apiserver-lb.cfg"
  ex "${PRIMARY_NODE}" "salt 'lab-worker02' sklite.enforce mode=full test=True --static --out=json" | py_yaml -c "import json,sys; v=json.load(sys.stdin)['lab-worker02']; assert v['drifted'] is True, v; print('PASS: full config drift detected on HAProxy')"
  run_bm enforce
  ex lab-worker02 "! grep -q HAPROXY_DRIFT /etc/haproxy/kube-apiserver-lb.cfg && systemctl is-active --quiet kube-apiserver-lb"
  ex "${PRIMARY_NODE}" "salt '*' sklite.enforce mode=full test=True --static --out=json" | py_yaml -c "import json,sys; d=json.load(sys.stdin); assert all(v.get('drifted') is False and v.get('failed_count')==0 for v in d.values()), d; print('PASS: Tier-3 orch.enforce restored 0-drift state')"
  run_bm health >/dev/null; run_bm certs >/dev/null; run_bm drift >/dev/null
  run_bm backup; run_bm rotate-certs --force
  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 2"
  for w in lab-worker01 lab-worker02; do ex "$w" "systemctl is-active --quiet kube-apiserver-lb kubelet kube-proxy"; done
  echo "PASS: Day-2 MOTD, sklite, backup, and forced cert rotation verified"
}

cmd_scale_and_rotate_key() {
  detect_engine
  ex "${PRIMARY_NODE}" "set -euo pipefail; export KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig
    kubectl delete secret enc-rot-test --ignore-not-found=true >/dev/null
    kubectl create secret generic enc-rot-test --from-literal=val=before-rotation
    set -a; . /etc/sysconfig/etcdctl; set +a; etcdctl get /registry/secrets/default/enc-rot-test | grep -aq 'k8s:enc:aesgcm:v1:key1:'"
  run_bm rotate-encryption-key
  ex "${PRIMARY_NODE}" "set -euo pipefail; export KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig
    [ \"\$(kubectl get secret enc-rot-test -o jsonpath='{.data.val}' | base64 -d)\" = 'before-rotation' ]
    set -a; . /etc/sysconfig/etcdctl; set +a
    [ -n \"\$(etcdctl get /registry/secrets/default/enc-rot-test | grep -aoE 'k8s:enc:aesgcm:v1:key-[0-9TZ]+:' | head -n1)\" ]
    ! grep -q 'name: key1' /var/lib/kubernetes/encryption-config.yaml
    kubectl delete secret enc-rot-test >/dev/null"

  start_one_node "lab-worker03" "$(cat "${LAB_DIR}/id_ed25519.pub")"
  printf '\n  - name: lab-worker03\n    ip: %s\n    ssh_host: 127.0.0.1\n    ssh_port: %s\n    roles:\n      - kube-minion\n' "$(ip_of lab-worker03)" "$(ssh_port_of lab-worker03)" >> "${LAB_DIR}/inventory.yaml"
  run_bm add-node --node lab-worker03
  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 3 && grep -q 'Workers(3)' /etc/motd"
  ex lab-worker03 "grep -q 'STATUS: READY' /etc/motd && systemctl is-active --quiet kube-apiserver-lb kubelet kube-proxy"
  run_bm remove-node --node lab-worker03
  ex "${PRIMARY_NODE}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 2 && ! salt-key -l acc | grep -qx lab-worker03 && grep -q 'Workers(2)' /etc/motd"
  echo "PASS: Encryption key rotation + 4th-node add/remove verified"
}

cmd_ha_failover_verify() {
  detect_engine
  for m in lab-master01 lab-master02 lab-master03; do ex "$m" "grep -q -- '--apiserver-count=3' /etc/systemd/system/kube-apiserver.service"; done
  ex lab-worker01 "grep -c '172.16.20.1[123]:6443 check' /etc/haproxy/kube-apiserver-lb.cfg | grep -qx 3"
  ex lab-master01 "systemctl stop kube-apiserver"; sleep 2
  ex lab-worker01 "for i in 1 2 3 4 5; do curl -fsS --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubelet.crt --key /etc/pki/kubelet.key https://127.0.0.1:16443/livez | grep -qx ok; done"
  ex lab-master02 "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig kubectl get nodes --no-headers | awk '\$2==\"Ready\"' | wc -l | grep -qx 1"
  ex lab-master01 "systemctl start kube-apiserver"
  for _ in $(seq 1 20); do ex lab-master01 "curl -fsS --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubectl-client-cert.crt --key /etc/pki/kubectl-client-cert.key https://172.16.20.11:6443/livez | grep -qx ok" && break; sleep 1; done
  echo "PASS: 3-master HAProxy failover and recovery verified"
}

dump_lab_diagnostics() {
  [ -n "${ENGINE_BIN:-}" ] || return 0
  echo "=== [lab-diag] Failure diagnostics ===" >&2
  "${ENGINE_BIN}" ps -a --filter "name=lab-" --format "table {{.Names}}\t{{.Status}}" >&2 || true
  "${ENGINE_BIN}" ps --format '{{.Names}}' | grep -qx "${PRIMARY_NODE}" && ex "${PRIMARY_NODE}" "if [ -f /var/lib/kubernetes/admin.kubeconfig ]; then export KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig; kubectl get nodes,pods -A -o wide || true; kubectl logs -n kube-system -l k8s-app=kube-dns --tail=20 --prefix=true || true; fi" >&2 || true
}

on_lab_exit() { local rc=$?; [ "${rc}" -ne 0 ] && dump_lab_diagnostics || true; [ "${KEEP}" != "true" ] && [ -n "${ENGINE_BIN:-}" ] && cmd_down || true; exit "${rc}"; }

[ "$#" -ge 1 ] || usage
CMD="$1"; shift
KEEP="false"; for a in "$@"; do [ "$a" = "--keep" ] && KEEP="true"; done

case "${CMD}" in
  -h|--help) usage 0 ;;
  up) cmd_up ;;
  deploy) cmd_deploy ;;
  day2) cmd_day2 ;;
  ssh) target="${1:-${PRIMARY_NODE}}"; exec ssh -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=${LAB_DIR}/known_hosts" -i "${LAB_DIR}/id_ed25519" -p "$(ssh_port_of "${target}")" "ops@127.0.0.1" ;;
  exec) detect_engine; [ "$#" -ge 3 ] && [ "$2" = "--" ] || usage; n="$1"; shift 2; "${ENGINE_BIN}" exec "$n" "$@" ;;
  status) detect_engine; "${ENGINE_BIN}" ps -a --filter "name=lab-" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" || true ;;
  down) cmd_down ;;
  plan|health|certs|drift|enforce|backup|verify|rotate-encryption-key) run_bm "${CMD}" "$@" ;;
  smoke) run_bm verify "$@" ;;
  rotate-certs) run_bm rotate-certs --force "$@" ;;
  e2e) trap on_lab_exit EXIT; cmd_up; cmd_deploy; cmd_day2; echo "ALL LAB E2E CHECKS PASSED!" ;;
  scale) trap on_lab_exit EXIT; cmd_up; LAB_SKIP_PLAN="${LAB_SKIP_PLAN:-1}" cmd_deploy; cmd_scale_and_rotate_key; echo "ALL LAB SCALE CHECKS PASSED!" ;;
  ha-failover) [ "${LAB_TOPO}" = "ha" ] || exec env LAB_TOPO=ha "$0" ha-failover "$@"; trap on_lab_exit EXIT; cmd_up; LAB_SKIP_PLAN="${LAB_SKIP_PLAN:-1}" cmd_deploy; cmd_ha_failover_verify; echo "ALL LAB HA FAILOVER CHECKS PASSED!" ;;
  *) echo "Unknown command: ${CMD}" >&2; usage ;;
esac
