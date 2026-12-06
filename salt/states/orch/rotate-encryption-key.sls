# Day-2 online zero-downtime Kubernetes Secret encryption key rotation (aesgcm)
# Procedure:
#   1. Backup etcd before rotating keys.
#   2. Prepend a newly generated 32-byte key on roles:ca (keeping the previous key second) and sync Mine.
#   3. Roll kube-apiserver serially (batch: 1) with both [new, old] keys active.
#   4. Re-encrypt all Secrets in all namespaces so etcd stores them under the new key.
#   5. Retire the old key on roles:ca, sync Mine, and roll kube-apiserver serially with only the new key.
#   6. Verify all Secrets remain readable under the new key alone.
#
# Usage:
#   salt-run state.orchestrate orch.rotate-encryption-key saltenv=prod

{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set primary_master = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kubeconfig = '/var/lib/kubernetes/admin.kubeconfig' %}

pre-rotate-enc-etcd-health:
  salt.function:
    - tgt: 'roles:etcd'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - timeout: 60
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; set -a && . /etc/sysconfig/etcdctl && set +a && etcdctl endpoint health'

rotate-enc-backup-etcd:
  salt.function:
    - tgt: 'roles:etcd'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - batch: 1
    - timeout: 120
    - arg:
      - 'systemctl start etcd-backup.service'
    - require:
      - salt: pre-rotate-enc-etcd-health

rotate-enc-prepend-new-key:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - |
        set -euo pipefail
        umask 077
        keyfile=/etc/pki/encryption-key
        new_name="key-$(date -u +%Y%m%dT%H%M%SZ)"
        new_b64="$(head -c 32 /dev/urandom | base64 -w 0)"
        old_line=""
        if [ -s "${keyfile}" ]; then
          first="$(head -n 1 "${keyfile}" | tr -d '\r\n')"
          case "${first}" in
            *:*) old_line="${first}" ;;
            *)   old_line="key1:${first}" ;;
          esac
        fi
        {
          printf '%s:%s\n' "${new_name}" "${new_b64}"
          [ -n "${old_line}" ] && printf '%s\n' "${old_line}"
        } > "${keyfile}.tmp"
        chmod 0400 "${keyfile}.tmp"
        mv -f "${keyfile}.tmp" "${keyfile}"
        echo "Activated dual-key rotation with primary key ${new_name}"
    - require:
      - salt: rotate-enc-backup-etcd

rotate-enc-sync-mine-dual:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: rotate-enc-prepend-new-key

rotate-enc-roll-apiserver-dual:
  salt.state:
    - tgt: 'roles:kube-master'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - kube-apiserver
    - require:
      - salt: rotate-enc-sync-mine-dual

rotate-enc-reencrypt-secrets:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - timeout: 300
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig={{ kubeconfig }} get secrets --all-namespaces -o json | kubectl --kubeconfig={{ kubeconfig }} replace -f -'
    - require:
      - salt: rotate-enc-roll-apiserver-dual

rotate-enc-retire-old-key:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - |
        set -euo pipefail
        umask 077
        keyfile=/etc/pki/encryption-key
        head -n 1 "${keyfile}" > "${keyfile}.tmp"
        chmod 0400 "${keyfile}.tmp"
        mv -f "${keyfile}.tmp" "${keyfile}"
        echo "Retired old encryption key; active key: $(cut -d: -f1 "${keyfile}")"
    - require:
      - salt: rotate-enc-reencrypt-secrets

rotate-enc-sync-mine-final:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: rotate-enc-retire-old-key

rotate-enc-roll-apiserver-final:
  salt.state:
    - tgt: 'roles:kube-master'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - kube-apiserver
    - require:
      - salt: rotate-enc-sync-mine-final

rotate-enc-verify-secrets:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; count=$(kubectl --kubeconfig={{ kubeconfig }} get secrets --all-namespaces --no-headers | wc -l); echo "Verified ${count} secrets readable after encryption key rotation"'
    - require:
      - salt: rotate-enc-roll-apiserver-final
