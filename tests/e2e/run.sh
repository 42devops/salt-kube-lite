#!/usr/bin/env bash
#
# End-to-end test: boot salt + minion01 + minion02 as privileged systemd
# containers in Podman, run orch.kubernetes, then run the KTHW smoke test.
#
# Usage: tests/e2e/run.sh [up|orch|smoke|down|all]   (default: all)
# Rerunnable: "up" recreates the nodes, "orch" and "smoke" reuse them.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENGINE_PREF="${ENGINE:-auto}"
detect_engine() {
  local podman_bin=""
  if command -v podman >/dev/null 2>&1; then
    podman_bin="$(command -v podman)"
  elif [ -x /opt/podman/bin/podman ]; then
    podman_bin="/opt/podman/bin/podman"
  fi
  case "${ENGINE_PREF}" in
    podman) PODMAN="${podman_bin:?podman not found}"; ENGINE_KIND="podman" ;;
    docker) PODMAN="$(command -v docker)"; ENGINE_KIND="docker" ;;
    *)
      if [ -n "${podman_bin}" ] && "${podman_bin}" info >/dev/null 2>&1; then
        PODMAN="${podman_bin}"; ENGINE_KIND="podman"
      elif command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        PODMAN="$(command -v docker)"; ENGINE_KIND="docker"
      else
        echo "ERROR: Neither Podman nor Docker daemon is running." >&2; exit 1
      fi
      ;;
  esac
}
detect_engine
IMAGE=salt-kube-lite-lab:ubuntu24
NET=skl-net
NODES=(salt minion01 minion02)
# bash 3.2 (macOS) has no associative arrays
ip_of() { case "$1" in salt) echo 172.16.10.10 ;; minion01) echo 172.16.10.21 ;; minion02) echo 172.16.10.22 ;; esac; }
roles_of() { case "$1" in salt) echo "salt ca kube-master etcd" ;; *) echo "kube-minion etcd" ;; esac; }

ex() { "${PODMAN}" exec "$1" bash -c "$2"; }

down() {
  for n in "${NODES[@]}"; do "${PODMAN}" rm -f "$n" >/dev/null 2>&1 || true; done
  for n in "${NODES[@]}"; do "${PODMAN}" volume rm -f "skl-$n-containerd" >/dev/null 2>&1 || true; done
  "${PODMAN}" network rm "${NET}" >/dev/null 2>&1 || true
}

up() {
  [ -d "${ROOT}/dist/formulas" ] || { echo "Run 'make download all' first" >&2; exit 1; }
  if [ "${ENGINE_KIND}" = "podman" ]; then
    "${PODMAN}" machine ssh "sudo modprobe -a overlay br_netfilter" >/dev/null 2>&1 || true
  fi
  "${PODMAN}" build -t "${IMAGE}" -f "${ROOT}/lab/Containerfile.ubuntu24" "${ROOT}/lab"
  down
  "${PODMAN}" network create --subnet 172.16.10.0/24 "${NET}" >/dev/null
  local hosts=()
  local n
  for n in "${NODES[@]}"; do hosts+=(--add-host "$n:$(ip_of "$n")"); done
  hosts+=(--add-host "server.kubernetes.local:$(ip_of salt)" --add-host "api-server.kubernetes.local:$(ip_of salt)")

  local engine_flags=()
  if [ "${ENGINE_KIND}" = "podman" ]; then
    engine_flags=(--privileged --systemd=always --cgroupns=private --tmpfs /run --tmpfs /tmp)
  else
    local cg_ver
    cg_ver="$("${PODMAN}" info --format '{{.CgroupVersion}}' 2>/dev/null || echo 2)"
    if [ "${cg_ver}" = "1" ]; then
      engine_flags=(--privileged -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp -v /sys/fs/cgroup:/sys/fs/cgroup:ro)
    else
      engine_flags=(--privileged --cgroupns=private -e container=docker --tmpfs /run --tmpfs /run/lock --tmpfs /tmp)
    fi
  fi

  for n in "${NODES[@]}"; do
    "${PODMAN}" volume create "skl-$n-containerd" >/dev/null
    "${PODMAN}" run -d --name "$n" --hostname "$n" \
      --network "${NET}" --ip "$(ip_of "$n")" "${hosts[@]}" \
      "${engine_flags[@]}" \
      -v "${ROOT}/dist:/srv:ro" \
      -v "skl-$n-containerd:/var/lib/containerd" \
      "${IMAGE}" >/dev/null
  done

  for n in "${NODES[@]}"; do
    for _ in $(seq 1 30); do ex "$n" 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"' && break; sleep 1; done
    local grains="netiface: eth0\nroles:"
    local r
    for r in $(roles_of "$n"); do grains+="\n  - $r"; done
    ex "$n" "mkdir -p /etc/salt/minion.d && printf '${grains}\n' > /etc/salt/grains
      printf 'master: salt\nmultiprocessing: false\nsaltenv: local\npillarenv_from_saltenv: True\nfeatures:\n  x509_v2: True\n' > /etc/salt/minion
      echo $n > /etc/salt/minion_id"
    # Podman bind-mounts /etc/hosts as a tmpfs single-file mount; Salt's
    # atomic-rename (file.blockreplace) hits EBUSY on it. Umount so it becomes a
    # regular writable file, then restore the podman-provided entries (which
    # include the --add-host records) so name resolution is preserved.
    ex "$n" "cp /etc/hosts /tmp/hosts.base && umount /etc/hosts && cp /tmp/hosts.base /etc/hosts && rm -f /tmp/hosts.base"
    if [ "${ENGINE_KIND}" = "docker" ]; then
      ex "$n" "mount --make-rshared /; [ -e /dev/kmsg ] || ln -s /dev/console /dev/kmsg"
      if ex "$n" "grep -qE '^nameserver[[:space:]]+127\.' /etc/resolv.conf 2>/dev/null"; then
        ex "$n" "if mountpoint -q /etc/resolv.conf 2>/dev/null; then umount /etc/resolv.conf 2>/dev/null || true; fi; printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf"
      fi
    fi
  done

  cat <<'EOF' | "${PODMAN}" exec -i salt tee /etc/salt/master >/dev/null
open_mode: False
auto_accept: False
timeout: 600
features:
  x509_v2: True
peer:
  .*:
    - x509.sign_remote_certificate
peer_run:
  .*:
    - match.compound_matches
file_roots:
  local:
    - /srv/salt/local
    - /srv/salt/local/roles
    - /srv/formulas
pillar_roots:
  local:
    - /srv/pillar/local
EOF
  ex salt "systemctl enable --now salt-master"
  for n in "${NODES[@]}"; do ex "$n" "systemctl enable --now salt-minion"; done

  # Explicitly accept only the expected cluster nodes (auto_accept is disabled).
  for _ in $(seq 1 60); do
    local accepted=0
    for n in "${NODES[@]}"; do
      if ex salt "test -f /etc/salt/pki/master/minions/$n"; then
        accepted=$((accepted + 1))
      elif ex salt "test -f /etc/salt/pki/master/minions_pre/$n"; then
        ex salt "salt-key -y -a '$n'" >/dev/null 2>&1 || true
      fi
    done
    [ "${accepted}" = "${#NODES[@]}" ] && break
    sleep 1
  done

  for _ in $(seq 1 60); do
    [ "$(ex salt "salt -t 5 '*' test.ping --out=txt 2>/dev/null | grep -c True" || true)" = "3" ] && break
    sleep 2
  done

  # Settle the salt-master config BEFORE orchestration. The salt-master state
  # (formulas/salt/master.sls) watches its config files and restarts the master
  # on change; if that happens mid-orchestration, the salt minion (same node)
  # drops the in-flight state.apply and the orch step times out with "did not
  # return a state result". Applying it now makes the later orch step a no-op.
  ex salt "salt -t 30 'salt' state.apply salt-master saltenv=local" >/dev/null 2>&1 || true
  ex salt "systemctl is-active salt-master" >/dev/null 2>&1 || ex salt "systemctl restart salt-master" || true
  for _ in $(seq 1 60); do
    [ "$(ex salt "salt -t 5 '*' test.ping --out=txt 2>/dev/null | grep -c True" || true)" = "3" ] && break
    sleep 2
  done
  # Record pre-restart salt-minion PIDs so we can wait deterministically for
  # salt.minion's async restart to complete before starting orch.kubernetes.
  local old_pids=()
  for n in "${NODES[@]}"; do
    old_pids+=("$(ex "$n" "systemctl show -p MainPID --value salt-minion")")
  done
  ex salt "salt '*' state.sls salt.minion saltenv=local" >/dev/null 2>&1 || true

  for _ in $(seq 1 30); do
    local restarted=0
    local i=0
    for n in "${NODES[@]}"; do
      local cur_pid
      cur_pid="$(ex "$n" "systemctl show -p MainPID --value salt-minion")"
      if [ -n "${cur_pid}" ] && [ "${cur_pid}" != "0" ] && [ "${cur_pid}" != "${old_pids[$i]}" ]; then
        restarted=$((restarted + 1))
      fi
      i=$((i + 1))
    done
    [ "${restarted}" = "${#NODES[@]}" ] && break
    sleep 1
  done

  for _ in $(seq 1 60); do
    [ "$(ex salt "salt -t 5 '*' test.ping --out=txt 2>/dev/null | grep -c True" || true)" = "3" ] && break
    sleep 2
  done
  ex salt "salt '*' test.ping"
}

orch() {
  ex salt "salt-run state.orchestrate orch.kubernetes saltenv=local --state-output=changes 2>&1 | tee /root/orch.log; test \${PIPESTATUS[0]} -eq 0"
}

smoke() {
  "${PODMAN}" exec -i salt bash -s < "${ROOT}/scripts/smoke-test.sh"

  echo ""
  echo "=== [P0 Security Verification] ==="
  # 1. Worker node must NOT be able to fetch ca.key, sa.key, or encryption.key from Salt Mine
  for secret_fun in ca.key sa.key encryption.key; do
    local out
    out="$(ex minion01 "salt-call --out=json mine.get 'roles:ca' '${secret_fun}' tgt_type=grain 2>/dev/null")"
    if ! echo "${out}" | grep -Eq '"local":[[:space:]]*\{\}'; then
      echo "FAIL: worker minion01 unexpectedly read ${secret_fun} from Salt Mine: ${out}" >&2
      exit 1
    fi
    echo "PASS: worker denied Mine read of ${secret_fun}"
  done

  # 2. Worker node must NOT be able to sign certs under kube_master policy
  local sign_out
  sign_out="$(ex minion01 "salt-call --out=json x509.create_certificate path=/tmp/p0-test.crt ca_server=salt signing_policy=kube_master CN=admin O=system:masters private_key=/etc/pki/kubelet.key 2>&1" || true)"
  if ! echo "${sign_out}" | grep -qi "not permitted"; then
    echo "FAIL: worker minion01 was not rejected by kube_master signing policy: ${sign_out}" >&2
    exit 1
  fi
  echo "PASS: worker rejected by kube_master x509 signing policy"

  # 3. Verify 1-year leaf cert lifetime (360..366 days) on kube-apiserver and kubelet
  "${PODMAN}" exec -i salt /opt/saltstack/salt/bin/python3 - <<'PY'
import datetime, subprocess
for cert in ("/etc/pki/kube-apiserver.crt", "/etc/pki/kubectl-client-cert.crt"):
    out = subprocess.check_output(["openssl", "x509", "-in", cert, "-noout", "-startdate", "-enddate"], text=True).splitlines()
    fmt = "%b %d %H:%M:%S %Y %Z"
    start = datetime.datetime.strptime(out[0].split("=", 1)[1].strip(), fmt)
    end = datetime.datetime.strptime(out[1].split("=", 1)[1].strip(), fmt)
    days = (end - start).days
    assert 360 <= days <= 366, f"{cert}: unexpected validity {days}d"
print("PASS: leaf certs validity is ~365 days")
PY

  # 4. Verify control-plane bind-address & absence of api/all=true & GA versions
  ex salt "! grep -q 'api/all=true' /etc/systemd/system/kube-apiserver.service"
  ex salt "grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-controller-manager.service"
  ex salt "grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-scheduler.service"
  ex salt "etcd --version | grep -q '3.5.36'"
  ex minion01 "containerd --version | grep -q '2.2.10'"
  ex minion01 "runc --version | grep -q '1.4.4'"
  echo "PASS: control-plane exposure tightened and GA binaries active (etcd 3.5.36, containerd 2.2.10, runc 1.4.4)"

  echo ""
  echo "=== [P1 HA & Network Verification] ==="
  # 1. Worker local L4 TCP HA proxy active on 127.0.0.1:16443 and serving /livez over TLS passthrough
  for w in minion01 minion02; do
    ex "$w" "systemctl is-active --quiet kube-apiserver-lb"
    ex "$w" "grep -q 'https://127.0.0.1:16443' /var/lib/kubelet/kubeconfig"
    ex "$w" "grep -q 'https://127.0.0.1:16443' /var/lib/kube-proxy/kubeconfig"
    ex "$w" "curl -fsS --max-time 5 --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubelet.crt --key /etc/pki/kubelet.key https://127.0.0.1:16443/livez | grep -qx ok"
  done
  echo "PASS: worker local L4 HA proxy active on 127.0.0.1:16443 (TLS passthrough /livez ok)"

  # 2. etcd 8GiB quota, auto-compaction, loopback metrics endpoint, and live defrag service/timer
  ex salt "curl -fsS --max-time 5 http://127.0.0.1:2381/metrics | grep 'etcd_server_quota_backend_bytes 8.589934592e+09' >/dev/null"
  ex salt "grep -q -- '--auto-compaction-retention=1' /etc/systemd/system/etcd.service"
  ex salt "systemctl is-enabled --quiet etcd-defrag.timer"
  ex salt "systemctl start etcd-defrag.service"
  echo "PASS: etcd 8GiB quota, auto-compaction, metrics (:2381), and live etcd-defrag verified"

  # 3. Expanded /16 Service CIDR (10.96.0.0/16 -> kubernetes 10.96.0.1, kube-dns 10.96.0.10)
  ex salt "test \"\$(kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get svc kubernetes -o jsonpath='{.spec.clusterIP}')\" = '10.96.0.1'"
  ex salt "test \"\$(kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')\" = '10.96.0.10'"
  echo "PASS: expanded 10.96.0.0/16 Service CIDR active (kubernetes=10.96.0.1, kube-dns=10.96.0.10)"

  echo ""
  echo "=== [P2 Node Protection & Observability Verification] ==="
  # 1. Kubelet reservations, eviction thresholds, and podPidsLimit active on workers
  ex minion01 "grep -q 'podPidsLimit: 4096' /var/lib/kubelet/kubelet-config.yaml && grep -q 'kubeReserved:' /var/lib/kubelet/kubelet-config.yaml && grep -q 'systemReserved:' /var/lib/kubelet/kubelet-config.yaml && grep -q 'evictionHard:' /var/lib/kubelet/kubelet-config.yaml"
  ex salt "kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get node minion01 -o jsonpath='{.status.allocatable.memory}' | grep -q Ki"
  echo "PASS: kubelet resource reservations, evictionHard, and podPidsLimit=4096 active"

  # 2. Chrony NTP config deployed on all nodes & monitoring configs valid YAML on control plane
  for n in "${NODES[@]}"; do
    ex "$n" "grep -q 'pool 0.pool.ntp.org' /etc/chrony/chrony.conf"
  done
  "${PODMAN}" exec -i salt /opt/saltstack/salt/bin/python3 - <<'PY'
import yaml
prom = yaml.safe_load(open("/etc/kubernetes/monitoring/prometheus-scrape.yaml"))
alerts = yaml.safe_load(open("/etc/kubernetes/monitoring/k8s-alerts.yaml"))
assert len(prom["scrape_configs"]) >= 6
assert len(alerts["groups"][0]["rules"]) >= 7
print("PASS: chrony NTP config on 3/3 nodes and monitoring scrape/alert YAML valid")
PY

  echo ""
  echo "=== [P3 Day-2 Operations Verification] ==="
  # 1. Live etcd snapshot backup + non-destructive restore drill
  ex salt "systemctl is-enabled --quiet etcd-backup.timer"
  ex salt "systemctl start etcd-backup.service"
  ex salt "/usr/local/bin/etcd-restore-verify.sh"
  echo "PASS: etcd-backup.timer enabled, live backup & restore-verify drill succeeded"

  # 2. Live Day-2 certificate rotation orchestration (orch.rotate-certs)
  ex salt "salt-run state.orchestrate orch.rotate-certs saltenv=local --state-output=changes 2>&1 | tee /root/orch-rotate.log; test \${PIPESTATUS[0]} -eq 0"
  echo "PASS: orch.rotate-certs succeeded with 0 failures"

  # 3. Live Day-2 rolling upgrade orchestration (orch.upgrade: backup -> etcd -> control plane -> cordon/drain/upgrade/uncordon workers -> addons)
  ex salt "salt-run state.orchestrate orch.upgrade saltenv=local --state-output=changes 2>&1 | tee /root/orch-upgrade.log; test \${PIPESTATUS[0]} -eq 0"
  ex salt "kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get nodes -o wide"
  echo "PASS: orch.upgrade rolling upgrade (pre-backup + worker cordon/drain/uncordon) succeeded"
}

case "${1:-all}" in
  up) up ;;
  orch) orch ;;
  smoke) smoke ;;
  down) down ;;
  all) up; orch; smoke ;;
  *) echo "usage: $0 [up|orch|smoke|down|all]" >&2; exit 2 ;;
esac
