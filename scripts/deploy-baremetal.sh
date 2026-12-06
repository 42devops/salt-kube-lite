#!/usr/bin/env bash
# Bare-metal Kubernetes deployment and Day-2 automation CLI over SSH.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INVENTORY="" OFFLINE_BUNDLE="" TARGET_NODE="" CMD=""
SKIP_PREFLIGHT="false" SKIP_VERIFY="false" SKIP_SYNC="${SKIP_SYNC:-false}" SKIP_LINT="${SKIP_LINT:-false}" FORCE_ROTATE="false" TEST_MODE="false"

usage() {
  local rc="${1:-2}"
  [ "${rc}" -eq 0 ] && exec 3>&1 || exec 3>&2
  cat <<'EOF' >&3
Usage: deploy-baremetal.sh -i <inventory.yaml> <command> [options]

Commands:
  preflight | render | bootstrap | sync | accept-keys | plan | orchestrate | verify | fetch-kubeconfig | deploy
  upgrade | rotate-certs [--force] | rotate-encryption-key | backup | health | certs | drift | enforce [--test]
  add-node --node <name> | remove-node --node <name>

Options:
  -i, --inventory PATH    Inventory YAML (required)
  --offline-bundle PATH   Unpack pre-built offline bundle instead of downloading
  --skip-preflight        Skip preflight during deploy
  --skip-verify           Skip verify during deploy
  --force                 Force immediate certificate rotation
  --test                  Dry-run preview mode (with enforce)
  --node NAME             Target node name (add-node / remove-node)
  -h, --help              Show help
EOF
  exit "${rc}"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -i|--inventory) [ "$#" -ge 2 ] || usage; INVENTORY="$2"; shift 2 ;;
    --offline-bundle) [ "$#" -ge 2 ] || usage; OFFLINE_BUNDLE="$2"; shift 2 ;;
    --skip-preflight) SKIP_PREFLIGHT="true"; shift ;;
    --skip-verify) SKIP_VERIFY="true"; shift ;;
    --force) FORCE_ROTATE="true"; shift ;;
    --test) TEST_MODE="true"; shift ;;
    --node) [ "$#" -ge 2 ] || usage; TARGET_NODE="$2"; shift 2 ;;
    -h|--help) usage 0 ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *) [ -z "${CMD}" ] && { CMD="$1"; shift; } || { echo "Unexpected argument: $1" >&2; usage; } ;;
  esac
done

[ -n "${CMD}" ] && [ -n "${INVENTORY}" ] || usage
[ -f "${INVENTORY}" ] || { echo "ERROR: Inventory not found: ${INVENTORY}" >&2; exit 1; }

py_yaml() {
  if python3 -c "import yaml" 2>/dev/null; then python3 -B "$@"
  elif command -v uv >/dev/null 2>&1; then uv run --with pyyaml "$@"
  else echo "ERROR: PyYAML or uv required." >&2; exit 1; fi
}

inv_env="$(py_yaml "${ROOT}/scripts/render-inventory.py" "${INVENTORY}" --emit-env)"
eval "${inv_env}"
[ -n "${INV_SSH_KEY}" ] && INV_SSH_KEY="${INV_SSH_KEY/#\~/$HOME}"

SSH_CONTROL_PATH="${SSH_CONTROL_PATH:-/tmp/skl-ssh-%C}"
SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ControlMaster=auto -o ControlPersist=120s -o "ControlPath=${SSH_CONTROL_PATH}")
[ -n "${SSH_KNOWN_HOSTS_FILE:-}" ] && SSH_OPTS+=(-o "UserKnownHostsFile=${SSH_KNOWN_HOSTS_FILE}")
[ -n "${INV_SSH_KEY}" ] && SSH_OPTS+=(-i "${INV_SSH_KEY}")

ssh_cmd_prefix() { [ "${INV_SSH_BECOME}" = "true" ] && [ "${INV_SSH_USER}" != "root" ] && echo "sudo bash -s" || echo "bash -s"; }
ssh_root() { printf 'export PATH="/usr/local/bin:${PATH}"\n%s\n' "$3" | ssh "${SSH_OPTS[@]}" -p "$2" "${INV_SSH_USER}@$1" "$(ssh_cmd_prefix)"; }
master_exec() { ssh_root "${INV_SALT_MASTER_SSH}" "${INV_SALT_MASTER_SSH_PORT}" "$1"; }

primary_master_endpoint() {
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    case ",${roles}," in *,kube-master,*) echo "${host}|${port}"; return 0 ;; esac
  done
  echo "${INV_SALT_MASTER_SSH}|${INV_SALT_MASTER_SSH_PORT}"
}

run_nodes_parallel() {
  local fn="$1" pids=() failed=0 rec name ip host port iface roles pid
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ] && continue
    "${fn}" "${name}" "${ip}" "${host}" "${port}" "${iface}" "${roles}" &
    pids+=("$!")
  done
  for pid in "${pids[@]}"; do wait "${pid}" || failed=$((failed + 1)); done
  [ "${failed}" -eq 0 ] || { echo "FAIL: ${failed} node(s) failed ${fn}." >&2; exit 1; }
}

preflight_one() {
  local name="$1" ip="$2" host="$3" port="$4" iface="$5" roles="$6" now
  now="$(date -u +%s)"
  ssh_root "${host}" "${port}" "set -euo pipefail
    . /etc/os-release
    case \"\${ID}\" in ubuntu|debian|rocky|almalinux|rhel|centos) ;; *) echo '[${name}] FAIL: unsupported OS \${ID}' >&2; exit 1 ;; esac
    cpus=\$(nproc); mem_mb=\$(awk '/MemTotal/ {printf \"%d\", \$2/1024}' /proc/meminfo); disk_gb=\$(df -BG --output=avail / | tail -n1 | tr -dc '0-9')
    [ \"\${cpus}\" -ge 2 ] || { echo '[${name}] FAIL: need >=2 vCPU' >&2; exit 1; }
    [ \"\${mem_mb}\" -ge 1800 ] || { echo '[${name}] FAIL: need >=2GiB RAM' >&2; exit 1; }
    [ \"\${disk_gb}\" -ge 10 ] || { echo '[${name}] FAIL: need >=10GiB free on /' >&2; exit 1; }
    skew=\$(( \$(date -u +%s) - ${now} )); [ \"\${skew}\" -lt 0 ] && skew=\$(( -skew ))
    [ \"\${skew}\" -le 30 ] || { echo '[${name}] FAIL: clock skew \${skew}s > 30s' >&2; exit 1; }
    nic='${iface}'; [ -z \"\${nic}\" ] && nic=\$(ip -o -4 addr show | awk '\$4 ~ /^${ip}\// {print \$2; exit}')
    [ -n \"\${nic}\" ] || { echo '[${name}] FAIL: IP ${ip} not found' >&2; exit 1; }
    modprobe overlay 2>/dev/null || true; modprobe br_netfilter 2>/dev/null || true
    case ',${roles},' in *,kube-minion,*) [ -e /proc/sys/net/bridge/bridge-nf-call-iptables ] || { echo '[${name}] FAIL: br_netfilter missing' >&2; exit 1; } ;; esac
    [ '${INV_KUBE_PROXY_MODE}' = 'ipvs' ] && modprobe ip_vs 2>/dev/null || true
    echo \"[${name}] PREFLIGHT OK (\${ID} \${VERSION_ID}, \${cpus}c/\${mem_mb}MiB/\${disk_gb}GiB, nic=\${nic})\"
  "
}

bootstrap_one() {
  local name="$1" ip="$2" host="$3" port="$4" iface="$5" roles="$6" is_master="false" roles_yaml="" r
  case ",${roles}," in *,salt,*) is_master="true" ;; esac
  IFS=',' read -ra arr <<< "${roles}"
  for r in "${arr[@]}"; do roles_yaml+="  - ${r}"$'\n'; done

  ssh_root "${host}" "${port}" "set -euo pipefail
    . /etc/os-release
    hostnamectl set-hostname '${name}' 2>/dev/null || hostname '${name}'
    swapoff -a || true
    [ -f /etc/fstab ] && sed -i.bak '/[[:space:]]swap[[:space:]]/s/^/#/' /etc/fstab || true
    grep -Eq '^[[:space:]]*${INV_SALT_MASTER_IP}[[:space:]].*\b${INV_SALT_MASTER_NAME}\b' /etc/hosts || printf '%s %s\n' '${INV_SALT_MASTER_IP}' '${INV_SALT_MASTER_NAME}' >> /etc/hosts
    nic='${iface}'; [ -z \"\${nic}\" ] && nic=\$(ip -o -4 addr show | awk '\$4 ~ /^${ip}\// {print \$2; exit}')
    [ -n \"\${nic}\" ] || { echo '[${name}] FAIL: cannot detect NIC for ${ip}' >&2; exit 1; }

    need=true
    if command -v salt-minion >/dev/null 2>&1 && salt-minion --version | grep -q '${INV_SALT_VERSION}\.'; then
      [ '${is_master}' != 'true' ] || command -v salt-master >/dev/null 2>&1 && need=false
    fi
    if [ \"\${need}\" = 'true' ]; then
      pkgs='salt-minion'; [ '${is_master}' = 'true' ] && pkgs='salt-master salt-minion rsync'
      case \"\${ID}\" in
        ubuntu|debian)
          mkdir -p /etc/apt/keyrings
          [ -f /etc/apt/keyrings/salt-archive-keyring.gpg ] || curl -fsSL https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public | gpg --dearmor -o /etc/apt/keyrings/salt-archive-keyring.gpg
          printf 'Types: deb\nURIs: https://packages.broadcom.com/artifactory/saltproject-deb\nSuites: stable\nComponents: main\nSigned-By: /etc/apt/keyrings/salt-archive-keyring.gpg\n' > /etc/apt/sources.list.d/salt.sources
          printf 'Package: salt-*\nPin: version ${INV_SALT_VERSION}.*\nPin-Priority: 1001\n' > /etc/apt/preferences.d/salt-pin-1001
          DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::http::Timeout=20 -o Acquire::Retries=3 update
          DEBIAN_FRONTEND=noninteractive apt-get install -y \${pkgs} ;;
        rocky|almalinux|rhel|centos)
          rpm --import https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public || true
          printf '[salt-repo]\nname=Salt repo\nbaseurl=https://packages.broadcom.com/artifactory/saltproject-rpm/\nskip_if_unavailable=True\npriority=10\nenabled=1\ngpgcheck=1\ngpgkey=https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public\n' > /etc/yum.repos.d/salt.repo
          dnf install -y \${pkgs} ;;
        *) echo '[${name}] FAIL: unsupported OS \${ID}' >&2; exit 1 ;;
      esac
    fi

    mkdir -p /etc/salt/minion.d; rm -f /etc/salt/minion
    printf '%s\n' '${name}' > /etc/salt/minion_id
    printf 'netiface: %s\nroles:\n%s' \"\${nic}\" '${roles_yaml}' > /etc/salt/grains
    printf 'master: %s\nmultiprocessing: True\nsaltenv: %s\npillarenv_from_saltenv: True\nfeatures:\n  x509_v2: True\n' '${INV_SALT_MASTER_NAME}' '${INV_ENV}' > /etc/salt/minion.d/minion.conf

    if [ '${is_master}' = 'true' ]; then
      mkdir -p /srv /etc/salt/master.d; rm -f /etc/salt/master
      cat > /etc/salt/master.d/master.conf <<EOMST
open_mode: False
auto_accept: False
timeout: 300
features:
  x509_v2: True
peer:
  .*: [x509.sign_remote_certificate]
peer_run:
  .*: [match.compound_matches]
file_roots:
  ${INV_ENV}: [/srv/salt/${INV_ENV}, /srv/salt/${INV_ENV}/roles, /srv/formulas]
pillar_roots:
  ${INV_ENV}: [/srv/pillar/${INV_ENV}]
EOMST
      systemctl enable --now salt-master && systemctl restart salt-master
    fi
    systemctl enable --now salt-minion && systemctl restart salt-minion
    echo \"[${name}] BOOTSTRAP OK (nic=\${nic})\"
  "
}

cmd_render() {
  echo "=== [render] env=${INV_ENV} arch=${INV_ARCH} ==="
  py_yaml "${ROOT}/scripts/render-inventory.py" "${INVENTORY}"
  if [ -n "${OFFLINE_BUNDLE}" ]; then "${ROOT}/scripts/offline-bundle.sh" unpack "${OFFLINE_BUNDLE}"
  else (cd "${ROOT}" && make download ARCH="${INV_ARCH}"); fi
  [ "${SKIP_LINT}" = "true" ] || (cd "${ROOT}" && make lint)
  (cd "${ROOT}" && make all env="${INV_ENV}" ARCH="${INV_ARCH}")
}

cmd_sync() {
  [ "${SKIP_SYNC}" = "true" ] && { echo "=== [sync] Skipped (SKIP_SYNC=true) ==="; return 0; }
  [ -d "${ROOT}/dist/formulas" ] || { echo "ERROR: ./dist not built. Run 'render' first." >&2; exit 1; }
  local rsh="ssh ${SSH_OPTS[*]} -p ${INV_SALT_MASTER_SSH_PORT}"
  local opts=(-a --inplace --delete -e "${rsh}")
  [ "${INV_SSH_BECOME}" = "true" ] && [ "${INV_SSH_USER}" != "root" ] && opts+=(--rsync-path="sudo rsync")
  rsync "${opts[@]}" "${ROOT}/dist/" "${INV_SSH_USER}@${INV_SALT_MASTER_SSH}:/srv/"
}

cmd_accept_keys() {
  local names=() rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ] && continue
    names+=("${name}")
  done
  local names_str="${names[*]}" names_csv
  names_csv="$(IFS=,; echo "${names[*]}")"

  echo "=== [accept-keys] Accepting ${#names[@]} Salt key(s) (auto_accept=False) ==="
  master_exec "set -euo pipefail
    for _ in \$(seq 1 120); do
      acc=0
      for n in ${names_str}; do
        if [ -f \"/etc/salt/pki/master/minions/\${n}\" ]; then acc=\$((acc + 1))
        elif [ -f \"/etc/salt/pki/master/minions_pre/\${n}\" ]; then salt-key -f \"\${n}\" || true; salt-key -y -a \"\${n}\"; fi
      done
      [ \"\${acc}\" -eq ${#names[@]} ] && break; sleep 0.5
    done
    for _ in \$(seq 1 40); do
      [ \"\$(salt -t 5 -L '${names_csv}' test.ping --out=txt 2>/dev/null | grep -c True || true)\" -eq ${#names[@]} ] && break; sleep 0.5
    done
  "

  if [ -z "${TARGET_NODE}" ]; then
    local old_pid out
    old_pid="$(master_exec "systemctl show -p MainPID --value salt-master")"
    out="$(master_exec "salt -t 30 '${INV_SALT_MASTER_NAME}' state.apply salt-master saltenv=${INV_ENV} --state-output=changes || true")"
    printf '%s\n' "${out}"
    if printf '%s\n' "${out}" | grep -q "salt-master-async-restart"; then
      master_exec "for _ in \$(seq 1 40); do p=\$(systemctl show -p MainPID --value salt-master); [ -n \"\${p}\" ] && [ \"\${p}\" != 0 ] && [ \"\${p}\" != '${old_pid}' ] && break; sleep 0.5; done"
    fi
    master_exec "systemctl is-active --quiet salt-master || systemctl restart salt-master
      for _ in \$(seq 1 40); do [ \"\$(salt -t 5 '*' test.ping --out=txt 2>/dev/null | grep -c True || true)\" -eq ${#INV_NODES[@]} ] && break; sleep 0.5; done"
  fi

  local old_pids=() tgt="${TARGET_NODE:-*}" out=""
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ] && continue
    old_pids+=("$(ssh_root "${host}" "${port}" "systemctl show -p MainPID --value salt-minion")")
  done
  out="$(master_exec "salt -t 30 '${tgt}' state.sls salt.minion saltenv=${INV_ENV} --state-output=changes || true")"
  printf '%s\n' "${out}"
  if printf '%s\n' "${out}" | grep -q "salt-minion-async-restart"; then
    for _ in $(seq 1 40); do
      local restarted=0 idx=0 cur
      for rec in "${INV_NODES[@]}"; do
        IFS='|' read -r name ip host port iface roles <<< "${rec}"
        [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ] && continue
        cur="$(ssh_root "${host}" "${port}" "systemctl show -p MainPID --value salt-minion")"
        [ -n "${cur}" ] && [ "${cur}" != "0" ] && [ "${cur}" != "${old_pids[$idx]}" ] && restarted=$((restarted + 1))
        idx=$((idx + 1))
      done
      [ "${restarted}" -eq "${#names[@]}" ] && break; sleep 0.5
    done
  fi
  master_exec "set -euo pipefail
    for _ in \$(seq 1 40); do [ \"\$(salt -t 5 -L '${names_csv}' test.ping --out=txt 2>/dev/null | grep -c True || true)\" -eq ${#names[@]} ] && break; sleep 0.5; done
    salt -t 30 '${tgt}' saltutil.sync_all saltenv=${INV_ENV}
    salt -t 30 '${tgt}' mine.update
  "
}

cmd_verify() {
  local pm_ssh pm_port
  IFS='|' read -r pm_ssh pm_port <<< "$(primary_master_endpoint)"
  ssh "${SSH_OPTS[@]}" -p "${pm_port}" "${INV_SSH_USER}@${pm_ssh}" "$(ssh_cmd_prefix)" < "${ROOT}/scripts/smoke-test.sh"
  ssh_root "${pm_ssh}" "${pm_port}" "set -euo pipefail
    echo '=== Production Invariants Check ==='
    ! grep -q 'api/all' /etc/systemd/system/kube-apiserver.service
    grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-controller-manager.service
    grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-scheduler.service
    systemctl is-enabled --quiet etcd-defrag.timer etcd-backup.timer
    systemctl start etcd-backup.service && /usr/local/bin/etcd-restore-verify.sh
    echo 'PASS: Production invariants verified on primary control plane.'
  "
}

cmd_fetch_kubeconfig() {
  local pm_ssh pm_port out="${KUBECONFIG_OUT:-${HOME}/.kube/salt-kube-lite-${INV_ENV}.config}"
  IFS='|' read -r pm_ssh pm_port <<< "$(primary_master_endpoint)"
  mkdir -p "$(dirname "${out}")"
  ssh_root "${pm_ssh}" "${pm_port}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig /usr/local/bin/kubectl config view --raw --flatten" \
    | sed "s|https://127\.0\.0\.1:${INV_API_PORT}|https://${INV_API_VIP}:${INV_API_PORT}|g" > "${out}.tmp"
  chmod 0600 "${out}.tmp" && mv -f "${out}.tmp" "${out}"
  echo "Saved kubeconfig: ${out}"
}

case "${CMD}" in
  preflight) run_nodes_parallel preflight_one ;;
  render) cmd_render ;;
  bootstrap) run_nodes_parallel bootstrap_one ;;
  sync) cmd_sync ;;
  accept-keys) cmd_accept_keys ;;
  plan) master_exec "salt-run state.orchestrate orch.kubernetes saltenv=${INV_ENV} test=True --state-output=changes" ;;
  orchestrate) master_exec "set -o pipefail; salt-run state.orchestrate orch.kubernetes saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-deploy.log" ;;
  verify) cmd_verify ;;
  fetch-kubeconfig) cmd_fetch_kubeconfig ;;
  deploy)
    [ "${SKIP_PREFLIGHT}" = "true" ] || run_nodes_parallel preflight_one
    cmd_render; run_nodes_parallel bootstrap_one; cmd_sync; cmd_accept_keys
    master_exec "set -o pipefail; salt-run state.orchestrate orch.kubernetes saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-deploy.log"
    [ "${SKIP_VERIFY}" = "true" ] || cmd_verify
    cmd_fetch_kubeconfig
    echo "=== BARE-METAL DEPLOYMENT COMPLETE (env=${INV_ENV}) ===" ;;
  upgrade)
    cmd_render; cmd_sync
    master_exec "set -o pipefail; salt-run state.orchestrate orch.upgrade saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-upgrade.log" ;;
  rotate-certs)
    extra=""; [ "${FORCE_ROTATE}" = "true" ] && extra="pillar='{\"force\": true}'"
    master_exec "salt-run state.orchestrate orch.rotate-certs saltenv=${INV_ENV} ${extra} --state-output=changes" ;;
  rotate-encryption-key)
    master_exec "set -o pipefail; salt-run state.orchestrate orch.rotate-encryption-key saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-rotate-encryption-key.log" ;;
  backup)
    IFS='|' read -r pm_ssh pm_port <<< "$(primary_master_endpoint)"
    ssh_root "${pm_ssh}" "${pm_port}" "systemctl start etcd-backup.service && /usr/local/bin/etcd-restore-verify.sh" ;;
  health|certs|drift) master_exec "salt '*' sklite.${CMD}" ;;
  enforce)
    extra=""; [ "${TEST_MODE}" = "true" ] && extra="pillar='{\"test\": true}'"
    master_exec "salt-run state.orchestrate orch.enforce saltenv=${INV_ENV} ${extra} --state-output=changes" ;;
  add-node)
    [ -n "${TARGET_NODE}" ] || { echo "ERROR: --node <name> required." >&2; exit 2; }
    printf '%s\n' "${INV_NODES[@]}" | grep -q "^${TARGET_NODE}|" || { echo "ERROR: Node '${TARGET_NODE}' not in ${INVENTORY}." >&2; exit 1; }
    run_nodes_parallel preflight_one; cmd_render; run_nodes_parallel bootstrap_one; cmd_sync; cmd_accept_keys
    master_exec "salt-run state.orchestrate orch.add-node saltenv=${INV_ENV} pillar='{\"node\": \"${TARGET_NODE}\"}' --state-output=changes" ;;
  remove-node)
    [ -n "${TARGET_NODE}" ] || { echo "ERROR: --node <name> required." >&2; exit 2; }
    master_exec "salt-run state.orchestrate orch.remove-node saltenv=${INV_ENV} pillar='{\"node\": \"${TARGET_NODE}\"}' --state-output=changes" ;;
  *) echo "Unknown command: ${CMD}" >&2; usage ;;
esac
