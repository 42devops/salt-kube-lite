{% from '_macros/kubectl.jinja' import orch_state, orch_fn with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set node = pillar.get('node', '') -%}
{%- set cni = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set pm = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kc = '/var/lib/kubernetes/admin.kubeconfig' -%}
{%- set bash = {'shell': '/bin/bash'} -%}

{% if not node %}
missing-node-pillar:
  test.fail_without_changes:
    - comment: "Required pillar 'node' not set."
{% elif node == pm and (masters | length) <= 1 %}
refuse-remove-sole-master:
  test.fail_without_changes:
    - comment: "Refusing to remove sole control-plane node '{{ node }}'."
{% else %}
{{ orch_fn('remove-node-mark-flag', node, 'grains.setval', env, arg=['removal_in_progress', True]) }}
{{ orch_fn('remove-node-drain', pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' cordon ' ~ node ~ ' && kubectl --kubeconfig=' ~ kc ~ ' drain ' ~ node ~ ' --ignore-daemonsets --delete-emptydir-data --force --timeout=300s'], req='remove-node-mark-flag') }}
{{ orch_fn('remove-node-stop-services', node, 'cmd.shell', env, arg=['systemctl disable --now kubelet kube-proxy kube-apiserver-lb containerd etcd 2>/dev/null || true'], req='remove-node-drain') }}
{{ orch_fn('remove-node-etcd-member', pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; if [ -f /etc/sysconfig/etcdctl ]; then set -a; . /etc/sysconfig/etcdctl; set +a; mid=$(etcdctl member list | awk -F, "\$3 ~ / ' ~ node ~ '\$/ {print \$1}"); [ -n "$mid" ] && etcdctl member remove "$mid" || true; fi'], req='remove-node-stop-services') }}
{{ orch_fn('remove-node-kubectl-delete', pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' delete node ' ~ node ~ ' --ignore-not-found=true'], req='remove-node-etcd-member') }}
remove-node-delete-salt-key:
  salt.wheel:
    - name: key.delete
    - match: {{ node }}
    - require: [salt: remove-node-kubectl-delete]
{{ orch_fn('remove-node-flush-mine-cache', 'roles:salt', 'cmd.shell', env, tgt_type='grain', arg=['rm -rf "/var/cache/salt/master/minions/' ~ node ~ '"'], req='remove-node-delete-salt-key') }}
{{ orch_state('remove-node-refresh-hosts', '*', ['etc-hosts', 'motd'], env, req='remove-node-flush-mine-cache') }}
{% if cni == 'bridge' %}
{{ orch_state('remove-node-refresh-routes', 'roles:(kube-master|kube-minion)', ['kube-cni.bridge.routes'], env, tgt_type='grain_pcre', req='remove-node-refresh-hosts') }}
{% endif %}
{% endif %}
