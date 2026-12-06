#!/usr/bin/env bash
#
# End-to-end bare-metal Kubernetes deployment and Day-2 automation CLI.
# Drives fresh Ubuntu 24.04 or Rocky/RHEL 9 servers over SSH from bare OS
# to a verified, hardened Kubernetes v1.32.3 cluster.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INVENTORY=""
OFFLINE_BUNDLE=""
SKIP_PREFLIGHT="false"
SKIP_VERIFY="false"
SKIP_SYNC="${SKIP_SYNC:-false}"
SKIP_LINT="${SKIP_LINT:-false}"
FORCE_ROTATE="false"
TARGET_NODE=""

usage() {
  local rc="${1:-2}"
  if [ "${rc}" -eq 0 ]; then
    exec 3>&1
  else
    exec 3>&2
  fi
  cat <<'EOF' >&3
Usage:
  deploy-baremetal.sh -i <inventory.yaml> <command> [options]

Commands:
  preflight        Check SSH, sudo, OS, hardware, clock skew, NICs, and kernel modules
  render           Validate inventory, render salt/pillar/<env>, download binaries, lint, build dist/
  bootstrap        Install Salt 3008 LTS and configure grains/master/minion on all nodes in parallel
  sync             Rsync ./dist to Salt Master /srv
  accept-keys      Explicitly accept inventory minion keys, converge salt.master/minion, verify ping
  plan             Dry-run preview (state.orchestrate orch.kubernetes test=True)
  orchestrate      Run orch.kubernetes to provision the cluster
  verify           Run KTHW smoke test and P0/P1/P2/P3 live verification checks
  fetch-kubeconfig Copy admin.kubeconfig to ~/.kube/salt-kube-lite-<env>.config
  deploy           Full zero-to-production run (preflight through fetch-kubeconfig)
  upgrade          Re-render/sync and execute serialized rolling upgrade (orch.upgrade)
  rotate-certs          Execute rolling certificate renewal/rotation (orch.rotate-certs; add --force to rotate early)
  rotate-encryption-key Execute zero-downtime aesgcm Secret encryption key rotation (orch.rotate-encryption-key)
  backup           Trigger etcd-backup.service and run non-destructive etcd-restore-verify.sh
  health           Inspect all cluster nodes via Salt module sklite.health
  certs            Audit X.509 certificate expiry across all nodes via Salt module sklite.certs
  drift            Detect binary version drift and stuck orchestration flags via sklite.drift
  add-node         Bootstrap and join a newly declared worker node (--node <name>)
  remove-node      Drain, stop services, remove etcd member/node, and revoke Salt key (--node <name>)

Options:
  -i, --inventory PATH       Path to inventory YAML (required)
  --offline-bundle PATH      Unpack pre-built offline bundle instead of downloading binaries
  --skip-preflight           Skip preflight phase during deploy
  --skip-verify              Skip post-deploy verification during deploy
  --force                    Force immediate certificate rotation (with rotate-certs)
  --node NAME                Target node name (with add-node / remove-node)
  -h, --help                 Show this help
EOF
  exit "${rc}"
}

CMD=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -i|--inventory) [ "$#" -ge 2 ] || usage; INVENTORY="$2"; shift 2 ;;
    --offline-bundle) [ "$#" -ge 2 ] || usage; OFFLINE_BUNDLE="$2"; shift 2 ;;
    --skip-preflight) SKIP_PREFLIGHT="true"; shift ;;
    --skip-verify) SKIP_VERIFY="true"; shift ;;
    --force) FORCE_ROTATE="true"; shift ;;
    --node) [ "$#" -ge 2 ] || usage; TARGET_NODE="$2"; shift 2 ;;
    -h|--help) usage 0 ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *)
      if [ -z "${CMD}" ]; then
        CMD="$1"; shift
      else
        echo "Unexpected argument: $1" >&2; usage
      fi
      ;;
  esac
done

[ -n "${CMD}" ] || usage
[ -n "${INVENTORY}" ] || { echo "ERROR: -i <inventory.yaml> is required." >&2; usage; }
[ -f "${INVENTORY}" ] || { echo "ERROR: Inventory file not found: ${INVENTORY}" >&2; exit 1; }

run_python_yaml() {
  if python3 -c "import yaml" 2>/dev/null; then
    python3 -B "$@"
  elif command -v uv >/dev/null 2>&1; then
    uv run --with pyyaml "$@"
  else
    echo "ERROR: PyYAML (python3-yaml) or 'uv' is required to parse inventory YAML." >&2
    exit 1
  fi
}

# Load validated inventory variables into current shell
eval "$(run_python_yaml "${ROOT}/scripts/render-inventory.py" "${INVENTORY}" --emit-env)"

# Expand leading ~ in SSH key path
if [ -n "${INV_SSH_KEY}" ]; then
  INV_SSH_KEY="${INV_SSH_KEY/#\~/$HOME}"
fi

SSH_CONTROL_PATH="${SSH_CONTROL_PATH:-/tmp/skl-ssh-%C}"
SSH_OPTS=(
  -o BatchMode=yes
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=10
  -o ControlMaster=auto
  -o ControlPersist=120s
  -o "ControlPath=${SSH_CONTROL_PATH}"
)
if [ -n "${SSH_KNOWN_HOSTS_FILE:-}" ]; then
  SSH_OPTS+=(-o "UserKnownHostsFile=${SSH_KNOWN_HOSTS_FILE}")
fi
if [ -n "${INV_SSH_KEY}" ]; then
  SSH_OPTS+=(-i "${INV_SSH_KEY}")
fi

ssh_root() {
  local host="$1"
  local port="$2"
  local script="$3"
  local wrapped="export PATH=\"/usr/local/bin:\${PATH}\""$'\n'"${script}"
  if [ "${INV_SSH_BECOME}" = "true" ] && [ "${INV_SSH_USER}" != "root" ]; then
    printf '%s\n' "${wrapped}" | ssh "${SSH_OPTS[@]}" -p "${port}" "${INV_SSH_USER}@${host}" "sudo bash -s"
  else
    printf '%s\n' "${wrapped}" | ssh "${SSH_OPTS[@]}" -p "${port}" "${INV_SSH_USER}@${host}" "bash -s"
  fi
}

master_exec() {
  ssh_root "${INV_SALT_MASTER_SSH}" "${INV_SALT_MASTER_SSH_PORT}" "$1"
}

primary_master_endpoint() {
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    case ",${roles}," in
      *,kube-master,*) echo "${host}|${port}"; return 0 ;;
    esac
  done
  echo "${INV_SALT_MASTER_SSH}|${INV_SALT_MASTER_SSH_PORT}"
}

node_record_by_name() {
  local want="$1"
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    if [ "${name}" = "${want}" ]; then
      echo "${rec}"
      return 0
    fi
  done
  return 1
}

preflight_one() {
  local name="$1" ip="$2" host="$3" port="$4" iface="$5" roles="$6"
  local local_epoch
  local_epoch="$(date -u +%s)"
  ssh_root "${host}" "${port}" "set -euo pipefail
    . /etc/os-release
    echo \"[${name}] OS=\${ID} \${VERSION_ID} arch=\$(uname -m)\"
    case \"\${ID}\" in
      ubuntu|debian|rocky|almalinux|rhel|centos) ;;
      *) echo \"[${name}] FAIL: unsupported OS \${ID}\" >&2; exit 1 ;;
    esac
    cpus=\$(nproc)
    mem_mb=\$(awk '/MemTotal/ {printf \"%d\", \$2/1024}' /proc/meminfo)
    disk_gb=\$(df -BG --output=avail / | tail -n1 | tr -dc '0-9')
    echo \"[${name}] CPU=\${cpus} RAM=\${mem_mb}MiB DiskFree=\${disk_gb}GiB\"
    [ \"\${cpus}\" -ge 2 ] || { echo \"[${name}] FAIL: need >= 2 vCPU (found \${cpus})\" >&2; exit 1; }
    [ \"\${mem_mb}\" -ge 1800 ] || { echo \"[${name}] FAIL: need >= 2GiB RAM (found \${mem_mb}MiB)\" >&2; exit 1; }
    [ \"\${disk_gb}\" -ge 10 ] || { echo \"[${name}] FAIL: need >= 10GiB free on / (found \${disk_gb}GiB)\" >&2; exit 1; }

    remote_epoch=\$(date -u +%s)
    skew=\$(( remote_epoch - ${local_epoch} ))
    [ \"\${skew}\" -lt 0 ] && skew=\$(( -skew ))
    echo \"[${name}] ClockSkew=\${skew}s\"
    [ \"\${skew}\" -le 30 ] || { echo \"[${name}] FAIL: clock skew \${skew}s exceeds 30s; sync NTP before deploying\" >&2; exit 1; }

    detected_iface=\"${iface}\"
    if [ -z \"\${detected_iface}\" ]; then
      detected_iface=\$(ip -o -4 addr show | awk '\$4 ~ /^${ip}\// {print \$2; exit}')
    fi
    if [ -z \"\${detected_iface}\" ]; then
      echo \"[${name}] FAIL: IP ${ip} not assigned to any interface on ${host}\" >&2
      exit 1
    fi
    echo \"[${name}] NIC=\${detected_iface} IP=${ip} Roles=${roles}\"

    modprobe overlay 2>/dev/null || true
    modprobe br_netfilter 2>/dev/null || true
    case ',${roles},' in
      *,kube-minion,*)
        if [ ! -e /proc/sys/net/bridge/bridge-nf-call-iptables ]; then
          echo \"[${name}] FAIL: br_netfilter kernel module is not loaded and could not be modprobed\" >&2
          exit 1
        fi
        ;;
    esac
    if [ \"${INV_KUBE_PROXY_MODE}\" = \"ipvs\" ]; then
      modprobe ip_vs 2>/dev/null || echo \"[${name}] WARN: ip_vs module unavailable; consider kube_proxy_mode=iptables\"
    fi
    echo \"[${name}] PREFLIGHT OK\"
  "
}

cmd_preflight() {
  echo "=== [preflight] Checking ${#INV_NODES[@]} bare-metal nodes in parallel ==="
  local pids=()
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    if [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ]; then
      continue
    fi
    preflight_one "${name}" "${ip}" "${host}" "${port}" "${iface}" "${roles}" &
    pids+=("$!")
  done
  local failed=0 pid
  for pid in "${pids[@]}"; do
    wait "${pid}" || failed=$((failed + 1))
  done
  [ "${failed}" -eq 0 ] || { echo "FAIL: ${failed} node(s) failed preflight." >&2; exit 1; }
  echo "=== [preflight] All checked nodes passed ==="
}

cmd_render() {
  echo "=== [render] Rendering salt/pillar/${INV_ENV}, preparing binaries (${INV_ARCH}), linting, building dist/ ==="
  run_python_yaml "${ROOT}/scripts/render-inventory.py" "${INVENTORY}"
  if [ -n "${OFFLINE_BUNDLE}" ]; then
    "${ROOT}/scripts/offline-bundle.sh" unpack "${OFFLINE_BUNDLE}"
  else
    (cd "${ROOT}" && make download ARCH="${INV_ARCH}")
  fi
  if [ "${SKIP_LINT}" != "true" ]; then
    (cd "${ROOT}" && make lint)
  fi
  (cd "${ROOT}" && make all env="${INV_ENV}" ARCH="${INV_ARCH}")
  echo "=== [render] ./dist ready for env=${INV_ENV} arch=${INV_ARCH} ==="
}

bootstrap_one() {
  local name="$1" ip="$2" host="$3" port="$4" iface="$5" roles="$6"
  local is_salt_master="false"
  case ",${roles}," in
    *,salt,*) is_salt_master="true" ;;
  esac

  local roles_yaml=""
  local r
  IFS=',' read -ra role_arr <<< "${roles}"
  for r in "${role_arr[@]}"; do
    roles_yaml+="  - ${r}"$'\n'
  done

  ssh_root "${host}" "${port}" "set -euo pipefail
    . /etc/os-release
    hostnamectl set-hostname '${name}' 2>/dev/null || hostname '${name}'
    swapoff -a || true
    [ -f /etc/fstab ] && sed -i.bak '/[[:space:]]swap[[:space:]]/s/^/#/' /etc/fstab || true

    # Seed Salt Master hostname resolution before first minion connection
    if ! grep -Eq '^[[:space:]]*${INV_SALT_MASTER_IP}[[:space:]].*\b${INV_SALT_MASTER_NAME}\b' /etc/hosts; then
      printf '%s %s\n' '${INV_SALT_MASTER_IP}' '${INV_SALT_MASTER_NAME}' >> /etc/hosts
    fi

    detected_iface='${iface}'
    if [ -z \"\${detected_iface}\" ]; then
      detected_iface=\$(ip -o -4 addr show | awk '\$4 ~ /^${ip}\// {print \$2; exit}')
    fi
    [ -n \"\${detected_iface}\" ] || { echo '[${name}] FAIL: cannot detect NIC for ${ip}' >&2; exit 1; }

    install_salt_deb() {
      mkdir -p /etc/apt/keyrings
      if [ ! -f /etc/apt/keyrings/salt-archive-keyring.gpg ]; then
        curl -fsSL https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public \
          | gpg --dearmor -o /etc/apt/keyrings/salt-archive-keyring.gpg
      fi
      cat > /etc/apt/sources.list.d/salt.sources <<'EOSRC'
Types: deb
URIs: https://packages.broadcom.com/artifactory/saltproject-deb
Suites: stable
Components: main
Signed-By: /etc/apt/keyrings/salt-archive-keyring.gpg
EOSRC
      printf 'Package: salt-*\nPin: version ${INV_SALT_VERSION}.*\nPin-Priority: 1001\n' > /etc/apt/preferences.d/salt-pin-1001
      DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::http::Timeout=20 -o Acquire::Retries=3 update
      local pkgs='salt-minion'
      [ '${is_salt_master}' = 'true' ] && pkgs='salt-master salt-minion rsync'
      DEBIAN_FRONTEND=noninteractive apt-get install -y \${pkgs}
    }

    install_salt_rpm() {
      rpm --import https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public || true
      cat > /etc/yum.repos.d/salt.repo <<'EORPM'
[salt-repo]
name=Salt repo for RHEL/Rocky
baseurl=https://packages.broadcom.com/artifactory/saltproject-rpm/
skip_if_unavailable=True
priority=10
enabled=1
enabled_metadata=1
gpgcheck=1
gpgkey=https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public
EORPM
      local pkgs='salt-minion'
      [ '${is_salt_master}' = 'true' ] && pkgs='salt-master salt-minion rsync'
      dnf install -y \${pkgs}
    }

    need_install=true
    if command -v salt-minion >/dev/null 2>&1 && salt-minion --version | grep -q '${INV_SALT_VERSION}\.'; then
      if [ '${is_salt_master}' != 'true' ] || command -v salt-master >/dev/null 2>&1; then
        need_install=false
      fi
    fi

    if [ \"\${need_install}\" = 'true' ]; then
      case \"\${ID}\" in
        ubuntu|debian) install_salt_deb ;;
        rocky|almalinux|rhel|centos) install_salt_rpm ;;
        *) echo '[${name}] FAIL: unsupported OS \${ID}' >&2; exit 1 ;;
      esac
    fi

    mkdir -p /etc/salt/minion.d
    rm -f /etc/salt/minion
    printf '%s\n' '${name}' > /etc/salt/minion_id
    cat > /etc/salt/grains <<EOGR
netiface: \${detected_iface}
roles:
${roles_yaml}EOGR

    cat > /etc/salt/minion.d/minion.conf <<EOMIN
master: ${INV_SALT_MASTER_NAME}
multiprocessing: True
saltenv: ${INV_ENV}
pillarenv_from_saltenv: True
features:
  x509_v2: True
EOMIN

    if [ '${is_salt_master}' = 'true' ]; then
      mkdir -p /srv /etc/salt/master.d
      rm -f /etc/salt/master
      cat > /etc/salt/master.d/master.conf <<EOMST
open_mode: False
auto_accept: False
timeout: 300
features:
  x509_v2: True
peer:
  .*:
    - x509.sign_remote_certificate
peer_run:
  .*:
    - match.compound_matches
file_roots:
  ${INV_ENV}:
    - /srv/salt/${INV_ENV}
    - /srv/salt/${INV_ENV}/roles
    - /srv/formulas
pillar_roots:
  ${INV_ENV}:
    - /srv/pillar/${INV_ENV}
EOMST
      systemctl enable salt-master
      systemctl restart salt-master
    fi

    systemctl enable salt-minion
    systemctl restart salt-minion
    echo '[${name}] BOOTSTRAP OK (NIC='\${detected_iface}')'
  "
}

cmd_bootstrap() {
  echo "=== [bootstrap] Installing Salt ${INV_SALT_VERSION} and configuring nodes in parallel ==="
  local pids=()
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    if [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ]; then
      continue
    fi
    bootstrap_one "${name}" "${ip}" "${host}" "${port}" "${iface}" "${roles}" &
    pids+=("$!")
  done
  local failed=0 pid
  for pid in "${pids[@]}"; do
    wait "${pid}" || failed=$((failed + 1))
  done
  [ "${failed}" -eq 0 ] || { echo "FAIL: ${failed} node(s) failed bootstrap." >&2; exit 1; }
  echo "=== [bootstrap] All targeted nodes bootstrapped ==="
}

cmd_sync() {
  if [ "${SKIP_SYNC}" = "true" ]; then
    echo "=== [sync] Skipped (SKIP_SYNC=true; /srv already mounted) ==="
    return 0
  fi
  [ -d "${ROOT}/dist/formulas" ] || { echo "ERROR: ./dist not built. Run 'render' first." >&2; exit 1; }
  echo "=== [sync] Pushing ./dist/ -> ${INV_SALT_MASTER_SSH}:${INV_SALT_MASTER_SSH_PORT}:/srv/ ==="
  local rsync_ssh="ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ControlMaster=auto -o ControlPersist=120s -o ControlPath=${SSH_CONTROL_PATH} -p ${INV_SALT_MASTER_SSH_PORT}"
  if [ -n "${SSH_KNOWN_HOSTS_FILE:-}" ]; then
    rsync_ssh+=" -o UserKnownHostsFile=${SSH_KNOWN_HOSTS_FILE}"
  fi
  if [ -n "${INV_SSH_KEY}" ]; then
    rsync_ssh+=" -i ${INV_SSH_KEY}"
  fi
  local rsync_opts=(-a --inplace --delete -e "${rsync_ssh}")
  if [ "${INV_SSH_BECOME}" = "true" ] && [ "${INV_SSH_USER}" != "root" ]; then
    rsync_opts+=(--rsync-path="sudo rsync")
  fi
  rsync "${rsync_opts[@]}" "${ROOT}/dist/" "${INV_SSH_USER}@${INV_SALT_MASTER_SSH}:/srv/"
  echo "=== [sync] Complete ==="
}

cmd_accept_keys() {
  local target_names=()
  local rec name ip host port iface roles
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    if [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ]; then
      continue
    fi
    target_names+=("${name}")
  done

  echo "=== [accept-keys] Explicitly accepting ${#target_names[@]} inventory Salt keys (auto_accept=False) ==="
  local names_str="${target_names[*]}"
  local names_csv
  names_csv="$(IFS=,; echo "${target_names[*]}")"
  master_exec "set -euo pipefail
    for _ in \$(seq 1 120); do
      accepted=0
      for n in ${names_str}; do
        if [ -f \"/etc/salt/pki/master/minions/\${n}\" ]; then
          accepted=\$((accepted + 1))
        elif [ -f \"/etc/salt/pki/master/minions_pre/\${n}\" ]; then
          echo \"Accepting key for \${n}:\"
          salt-key -f \"\${n}\" || true
          salt-key -y -a \"\${n}\"
        fi
      done
      [ \"\${accepted}\" -eq ${#target_names[@]} ] && break
      sleep 0.5
    done

    for _ in \$(seq 1 40); do
      ok=\$(salt -t 5 -L '${names_csv}' test.ping --out=txt 2>/dev/null | grep -c True || true)
      [ \"\${ok}\" -eq ${#target_names[@]} ] && break
      sleep 0.5
    done
  "

  if [ -z "${TARGET_NODE}" ]; then
    echo "=== [accept-keys] Converging salt.master and salt.minion ==="
    local old_master_pid master_out
    old_master_pid="$(master_exec "systemctl show -p MainPID --value salt-master")"
    master_out="$(master_exec "salt -t 30 '${INV_SALT_MASTER_NAME}' state.apply salt-master saltenv=${INV_ENV} --state-output=changes || true")"
    printf '%s\n' "${master_out}"
    if printf '%s\n' "${master_out}" | grep -q "salt-master-async-restart"; then
      master_exec "set -euo pipefail
        for _ in \$(seq 1 40); do
          cur_pid=\$(systemctl show -p MainPID --value salt-master)
          if [ -n \"\${cur_pid}\" ] && [ \"\${cur_pid}\" != '0' ] && [ \"\${cur_pid}\" != '${old_master_pid}' ]; then
            break
          fi
          sleep 0.5
        done
      "
    fi
    master_exec "set -euo pipefail
      systemctl is-active --quiet salt-master || systemctl restart salt-master
      for _ in \$(seq 1 40); do
        ok=\$(salt -t 5 '*' test.ping --out=txt 2>/dev/null | grep -c True || true)
        [ \"\${ok}\" -eq ${#INV_NODES[@]} ] && break
        sleep 0.5
      done
    "
  fi

  # Record pre-restart salt-minion MainPIDs on targeted nodes, apply salt.minion, then wait only if restarted
  local old_pids=()
  for rec in "${INV_NODES[@]}"; do
    IFS='|' read -r name ip host port iface roles <<< "${rec}"
    if [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ]; then
      continue
    fi
    old_pids+=("$(ssh_root "${host}" "${port}" "systemctl show -p MainPID --value salt-minion")")
  done

  local minion_tgt="*"
  [ -n "${TARGET_NODE}" ] && minion_tgt="${TARGET_NODE}"
  local minion_out=""
  minion_out="$(master_exec "salt -t 30 '${minion_tgt}' state.sls salt.minion saltenv=${INV_ENV} --state-output=changes || true")"
  printf '%s\n' "${minion_out}"

  if printf '%s\n' "${minion_out}" | grep -q "salt-minion-async-restart"; then
    for _ in $(seq 1 40); do
      local restarted=0 idx=0
      for rec in "${INV_NODES[@]}"; do
        IFS='|' read -r name ip host port iface roles <<< "${rec}"
        if [ -n "${TARGET_NODE}" ] && [ "${name}" != "${TARGET_NODE}" ]; then
          continue
        fi
        local cur_pid
        cur_pid="$(ssh_root "${host}" "${port}" "systemctl show -p MainPID --value salt-minion")"
        if [ -n "${cur_pid}" ] && [ "${cur_pid}" != "0" ] && [ "${cur_pid}" != "${old_pids[$idx]}" ]; then
          restarted=$((restarted + 1))
        fi
        idx=$((idx + 1))
      done
      [ "${restarted}" -eq "${#target_names[@]}" ] && break
      sleep 0.5
    done
  fi

  master_exec "set -euo pipefail
    for _ in \$(seq 1 40); do
      ok=\$(salt -t 5 -L '${names_csv}' test.ping --out=txt 2>/dev/null | grep -c True || true)
      [ \"\${ok}\" -eq ${#target_names[@]} ] && break
      sleep 0.5
    done
    salt -t 30 '${minion_tgt}' saltutil.sync_all saltenv=${INV_ENV}
    salt -t 30 '${minion_tgt}' mine.update
  "
}

cmd_plan() {
  echo "=== [plan] Running dry-run preview (orch.kubernetes saltenv=${INV_ENV} test=True) ==="
  master_exec "salt-run state.orchestrate orch.kubernetes saltenv=${INV_ENV} test=True --state-output=changes"
}

cmd_orchestrate() {
  echo "=== [orchestrate] Executing orch.kubernetes (saltenv=${INV_ENV}) ==="
  master_exec "set -o pipefail; salt-run state.orchestrate orch.kubernetes saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-deploy.log"
}

cmd_verify() {
  echo "=== [verify] Running KTHW Lab 12 smoke test and production invariant checks ==="
  local pm_ep pm_ssh pm_port
  pm_ep="$(primary_master_endpoint)"
  IFS='|' read -r pm_ssh pm_port <<< "${pm_ep}"
  if [ "${INV_SSH_BECOME}" = "true" ] && [ "${INV_SSH_USER}" != "root" ]; then
    ssh "${SSH_OPTS[@]}" -p "${pm_port}" "${INV_SSH_USER}@${pm_ssh}" "sudo bash -s" < "${ROOT}/scripts/smoke-test.sh"
  else
    ssh "${SSH_OPTS[@]}" -p "${pm_port}" "${INV_SSH_USER}@${pm_ssh}" "bash -s" < "${ROOT}/scripts/smoke-test.sh"
  fi

  ssh_root "${pm_ssh}" "${pm_port}" "set -euo pipefail
    echo '=== Production Invariants Check ==='
    ! grep -q 'api/all' /etc/systemd/system/kube-apiserver.service
    grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-controller-manager.service
    grep -q -- '--bind-address=127.0.0.1' /etc/systemd/system/kube-scheduler.service
    systemctl is-enabled --quiet etcd-defrag.timer
    systemctl is-enabled --quiet etcd-backup.timer
    systemctl start etcd-backup.service
    /usr/local/bin/etcd-restore-verify.sh
    test -f /etc/kubernetes/monitoring/prometheus-scrape.yaml
    test -f /etc/kubernetes/monitoring/k8s-alerts.yaml
    echo 'PASS: Production invariants verified on primary control plane.'
  "
}

cmd_fetch_kubeconfig() {
  local pm_ep pm_ssh pm_port out_file
  pm_ep="$(primary_master_endpoint)"
  IFS='|' read -r pm_ssh pm_port <<< "${pm_ep}"
  out_file="${KUBECONFIG_OUT:-${HOME}/.kube/salt-kube-lite-${INV_ENV}.config}"
  mkdir -p "$(dirname "${out_file}")"
  echo "=== [fetch-kubeconfig] Exporting flattened admin.kubeconfig -> ${out_file} ==="
  ssh_root "${pm_ssh}" "${pm_port}" "KUBECONFIG=/var/lib/kubernetes/admin.kubeconfig /usr/local/bin/kubectl config view --raw --flatten" \
    | sed "s|https://127\.0\.0\.1:${INV_API_PORT}|https://${INV_API_VIP}:${INV_API_PORT}|g" \
    > "${out_file}.tmp"
  chmod 0600 "${out_file}.tmp"
  mv -f "${out_file}.tmp" "${out_file}"
  echo "Saved kubeconfig: ${out_file}"
  echo "Use: export KUBECONFIG=${out_file} && kubectl get nodes -o wide"
}

cmd_deploy() {
  if [ "${SKIP_PREFLIGHT}" != "true" ]; then
    cmd_preflight
  fi
  cmd_render
  cmd_bootstrap
  cmd_sync
  cmd_accept_keys
  cmd_orchestrate
  if [ "${SKIP_VERIFY}" != "true" ]; then
    cmd_verify
  fi
  cmd_fetch_kubeconfig
  echo "=== BARE-METAL DEPLOYMENT COMPLETE (env=${INV_ENV}) ==="
}

cmd_upgrade() {
  cmd_render
  cmd_sync
  echo "=== [upgrade] Executing serialized rolling upgrade (orch.upgrade saltenv=${INV_ENV}) ==="
  master_exec "set -o pipefail; salt-run state.orchestrate orch.upgrade saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-upgrade.log"
}

cmd_rotate_certs() {
  echo "=== [rotate-certs] Executing orch.rotate-certs (saltenv=${INV_ENV}, force=${FORCE_ROTATE}) ==="
  if [ "${FORCE_ROTATE}" = "true" ]; then
    master_exec "salt-run state.orchestrate orch.rotate-certs saltenv=${INV_ENV} pillar='{\"force\": true}' --state-output=changes"
  else
    master_exec "salt-run state.orchestrate orch.rotate-certs saltenv=${INV_ENV} --state-output=changes"
  fi
}

cmd_rotate_encryption_key() {
  echo "=== [rotate-encryption-key] Executing orch.rotate-encryption-key (saltenv=${INV_ENV}) ==="
  master_exec "set -o pipefail; salt-run state.orchestrate orch.rotate-encryption-key saltenv=${INV_ENV} --state-output=changes 2>&1 | tee /root/orch-rotate-encryption-key.log"
}

cmd_backup() {
  local pm_ep pm_ssh pm_port
  pm_ep="$(primary_master_endpoint)"
  IFS='|' read -r pm_ssh pm_port <<< "${pm_ep}"
  echo "=== [backup] Running etcd-backup.service and non-destructive restore drill ==="
  ssh_root "${pm_ssh}" "${pm_port}" "systemctl start etcd-backup.service && /usr/local/bin/etcd-restore-verify.sh"
}

cmd_health() {
  echo "=== [health] Running Salt sklite.health across all cluster nodes ==="
  master_exec "salt '*' sklite.health"
}

cmd_certs() {
  echo "=== [certs] Auditing /etc/pki/*.crt expiry via Salt sklite.certs ==="
  master_exec "salt '*' sklite.certs"
}

cmd_drift() {
  echo "=== [drift] Checking binary version drift and stuck flags via Salt sklite.drift ==="
  master_exec "salt '*' sklite.drift"
}

cmd_add_node() {
  [ -n "${TARGET_NODE}" ] || { echo "ERROR: --node <name> is required for add-node." >&2; exit 2; }
  node_record_by_name "${TARGET_NODE}" >/dev/null || { echo "ERROR: Node '${TARGET_NODE}' not found in ${INVENTORY}." >&2; exit 1; }
  cmd_preflight
  cmd_render
  cmd_bootstrap
  cmd_sync
  cmd_accept_keys
  echo "=== [add-node] Joining ${TARGET_NODE} via orch.add-node ==="
  master_exec "salt-run state.orchestrate orch.add-node saltenv=${INV_ENV} pillar='{\"node\": \"${TARGET_NODE}\"}' --state-output=changes"
}

cmd_remove_node() {
  [ -n "${TARGET_NODE}" ] || { echo "ERROR: --node <name> is required for remove-node." >&2; exit 2; }
  echo "=== [remove-node] Draining and removing ${TARGET_NODE} via orch.remove-node ==="
  master_exec "salt-run state.orchestrate orch.remove-node saltenv=${INV_ENV} pillar='{\"node\": \"${TARGET_NODE}\"}' --state-output=changes"
}

case "${CMD}" in
  preflight) cmd_preflight ;;
  render) cmd_render ;;
  bootstrap) cmd_bootstrap ;;
  sync) cmd_sync ;;
  accept-keys) cmd_accept_keys ;;
  plan) cmd_plan ;;
  orchestrate) cmd_orchestrate ;;
  verify) cmd_verify ;;
  fetch-kubeconfig) cmd_fetch_kubeconfig ;;
  deploy) cmd_deploy ;;
  upgrade) cmd_upgrade ;;
  rotate-certs) cmd_rotate_certs ;;
  rotate-encryption-key) cmd_rotate_encryption_key ;;
  backup) cmd_backup ;;
  health) cmd_health ;;
  certs) cmd_certs ;;
  drift) cmd_drift ;;
  add-node) cmd_add_node ;;
  remove-node) cmd_remove_node ;;
  *) echo "Unknown command: ${CMD}" >&2; usage ;;
esac
