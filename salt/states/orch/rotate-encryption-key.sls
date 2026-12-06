{% from '_macros/kubectl.jinja' import orch_state, orch_fn, etcd_health_gate with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set pm = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kc = '/var/lib/kubernetes/admin.kubeconfig' -%}
{%- set bash = {'shell': '/bin/bash'} -%}
{%- set prepend_cmd = 'set -euo pipefail; umask 077; kf=/etc/pki/encryption-key; nn="key-$(date -u +%Y%m%dT%H%M%SZ)"; nb="$(head -c 32 /dev/urandom | base64 -w 0)"; ol=""; if [ -s "$kf" ]; then f="$(head -n 1 "$kf" | tr -d "\\r\\n")"; case "$f" in *:*) ol="$f" ;; *) ol="key1:$f" ;; esac; fi; { printf "%s:%s\\n" "$nn" "$nb"; [ -n "$ol" ] && printf "%s\\n" "$ol"; } > "$kf.tmp" && chmod 0400 "$kf.tmp" && mv -f "$kf.tmp" "$kf" && echo "Activated dual-key rotation with $nn"' -%}
{%- set retire_cmd = 'set -euo pipefail; umask 077; head -n 1 /etc/pki/encryption-key > /etc/pki/encryption-key.tmp && chmod 0400 /etc/pki/encryption-key.tmp && mv -f /etc/pki/encryption-key.tmp /etc/pki/encryption-key && echo "Retired old key; active: $(cut -d: -f1 /etc/pki/encryption-key)"' -%}

{{ etcd_health_gate('pre-rotate-enc-etcd-health', env) }}
{{ orch_fn('rotate-enc-backup-etcd', 'roles:etcd', 'cmd.shell', env, tgt_type='grain', batch=1, timeout=120, arg=['systemctl start etcd-backup.service'], req='pre-rotate-enc-etcd-health') }}
{{ orch_fn('rotate-enc-prepend-new-key', 'roles:ca', 'cmd.shell', env, tgt_type='grain', kwarg=bash, arg=[prepend_cmd], req='rotate-enc-backup-etcd') }}
{{ orch_fn('rotate-enc-sync-mine-dual', 'roles:ca', 'mine.update', env, tgt_type='grain', req='rotate-enc-prepend-new-key') }}
{{ orch_state('rotate-enc-roll-apiserver-dual', 'roles:kube-master', ['kube-apiserver'], env, tgt_type='grain', batch=1, timeout=300, req='rotate-enc-sync-mine-dual') }}
{{ orch_fn('rotate-enc-reencrypt-secrets', pm, 'cmd.shell', env, timeout=300, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' get secrets --all-namespaces -o json | kubectl --kubeconfig=' ~ kc ~ ' replace -f -'], req='rotate-enc-roll-apiserver-dual') }}
{{ orch_fn('rotate-enc-retire-old-key', 'roles:ca', 'cmd.shell', env, tgt_type='grain', kwarg=bash, arg=[retire_cmd], req='rotate-enc-reencrypt-secrets') }}
{{ orch_fn('rotate-enc-sync-mine-final', 'roles:ca', 'mine.update', env, tgt_type='grain', req='rotate-enc-retire-old-key') }}
{{ orch_state('rotate-enc-roll-apiserver-final', 'roles:kube-master', ['kube-apiserver'], env, tgt_type='grain', batch=1, timeout=300, req='rotate-enc-sync-mine-final') }}
{{ orch_fn('rotate-enc-verify-secrets', pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; count=$(kubectl --kubeconfig=' ~ kc ~ ' get secrets --all-namespaces --no-headers | wc -l); echo "Verified ${count} secrets readable after encryption key rotation"'], req='rotate-enc-roll-apiserver-final') }}
