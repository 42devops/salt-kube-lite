{% from '_macros/kubectl.jinja' import orch_state, orch_fn, etcd_health_gate with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set cni = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set lb = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set worker_sls = ['swap.disable'] + (['kube-apiserver-lb'] if lb == 'local' else []) + ['kube-cni', 'containerd', 'kubelet'] + ([] if (cni == 'cilium' and kpr) else ['kube-proxy']) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set etcd_list = (salt['saltutil.runner']('mine.get', tgt='roles:etcd', fun='network.ip_addrs', tgt_type='grain') or {}).keys() | list | sort -%}
{%- set worker_list = (salt['saltutil.runner']('mine.get', tgt='roles:kube-minion', fun='network.ip_addrs', tgt_type='grain') or {}).keys() | list | sort -%}
{%- set pm = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kc = '/var/lib/kubernetes/admin.kubeconfig' -%}
{%- set bash = {'shell': '/bin/bash'} -%}

{{ etcd_health_gate('pre-upgrade-etcd-health', env) }}
{{ orch_fn('set-update-in-progress', '*', 'grains.setval', env, arg=['update_in_progress', True], req='pre-upgrade-etcd-health') }}
{{ orch_fn('upgrade-sync-all', '*', 'saltutil.sync_all', env, kwarg={'refresh': True}, req='set-update-in-progress') }}
{{ orch_fn('upgrade-update-mine', '*', 'mine.update', env, req='upgrade-sync-all') }}
{{ orch_fn('pre-upgrade-etcd-backup', 'roles:etcd', 'cmd.shell', env, tgt_type='grain', batch=1, timeout=120, kwarg=bash, arg=['systemctl start etcd-backup.service'], req='upgrade-update-mine') }}

{%- set prev_etcd = 'pre-upgrade-etcd-backup' %}
{%- if etcd_list %}
{%- for m in etcd_list %}
{{ orch_state('upgrade-etcd-' ~ m, m, ['etcd'], env, timeout=300, req=prev_etcd) }}
{{ orch_fn('verify-etcd-quorum-' ~ m, m, 'cmd.shell', env, timeout=60, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; set -a && . /etc/sysconfig/etcdctl && set +a && etcdctl endpoint health && etcdctl endpoint status --write-out=table'], req='upgrade-etcd-' ~ m) }}
{%- set prev_etcd = 'verify-etcd-quorum-' ~ m %}
{%- endfor %}
{%- else %}
{{ orch_state('upgrade-etcd-rolling', 'roles:etcd', ['etcd'], env, tgt_type='grain', batch=1, timeout=300, req='pre-upgrade-etcd-backup') }}
{%- set prev_etcd = 'upgrade-etcd-rolling' %}
{%- endif %}

{{ orch_state('upgrade-control-plane-rolling', 'roles:kube-master', ['kube-apiserver', 'kube-controller-manager', 'kube-scheduler'], env, tgt_type='grain', batch=1, timeout=300, req=prev_etcd) }}

{%- set prev_w = 'upgrade-control-plane-rolling' %}
{%- for w in worker_list %}
{{ orch_fn('cordon-drain-' ~ w, pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' cordon ' ~ w ~ ' && kubectl --kubeconfig=' ~ kc ~ ' drain ' ~ w ~ ' --ignore-daemonsets --delete-emptydir-data --force --timeout=300s'], req=prev_w) }}
{{ orch_state('upgrade-worker-' ~ w, w, worker_sls, env, timeout=300, req='cordon-drain-' ~ w) }}
{{ orch_fn('uncordon-verify-' ~ w, pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' wait --for=condition=Ready node/' ~ w ~ ' --timeout=180s && kubectl --kubeconfig=' ~ kc ~ ' uncordon ' ~ w], req='upgrade-worker-' ~ w) }}
{%- set prev_w = 'uncordon-verify-' ~ w %}
{%- endfor %}

{{ orch_state('upgrade-addons', pm, ['kube-addons', 'kube-addons.coredns.deployment-wait'], env, req=prev_w) }}
{{ orch_fn('clear-update-in-progress', '*', 'grains.delval', env, arg=['update_in_progress'], kwarg={'destructive': True}, req='upgrade-addons') }}
{{ orch_state('upgrade-refresh-motd', 'roles:(ca|salt|kube-master|kube-minion|etcd)', ['motd'], env, tgt_type='grain_pcre', req='clear-update-in-progress') }}
