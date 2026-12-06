{% from '_macros/kubectl.jinja' import orch_state, orch_fn with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set node = pillar.get('node', '') -%}
{%- set cni = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set lb = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set worker_sls = ['swap.disable'] + (['kube-apiserver-lb'] if lb == 'local' else []) + ['kube-cni', 'containerd', 'kubelet'] + ([] if (cni == 'cilium' and kpr) else ['kube-proxy']) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set pm = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kc = '/var/lib/kubernetes/admin.kubeconfig' -%}

{% if not node %}
missing-node-pillar:
  test.fail_without_changes:
    - comment: "Required pillar 'node' not set."
{% else %}
{{ orch_fn('add-node-sync', node, 'saltutil.sync_all', env, kwarg={'refresh': True}) }}
{{ orch_fn('add-node-mine', node, 'mine.update', env, req='add-node-sync') }}
{{ orch_state('add-node-base', node, ['packages', 'sysctl', 'etc-hosts', 'chrony'], env, req='add-node-mine') }}
{{ orch_state('add-node-certs', node, ['caserver.ca-cert', 'cert'], env, req='add-node-base') }}
{{ orch_state('add-node-worker', node, worker_sls, env, req='add-node-certs') }}
{{ orch_state('add-node-refresh-cluster-hosts', '*', ['etc-hosts', 'motd'], env, req='add-node-worker') }}
{% if cni == 'bridge' %}
{{ orch_state('add-node-refresh-pod-routes', 'roles:(kube-master|kube-minion)', ['kube-cni.bridge.routes'], env, tgt_type='grain_pcre', req='add-node-refresh-cluster-hosts') }}
{% endif %}
{{ orch_fn('add-node-verify-ready', pm, 'cmd.shell', env, kwarg={'shell': '/bin/bash'}, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' wait --for=condition=Ready node/' ~ node ~ ' --timeout=180s'], req='add-node-refresh-pod-routes' if cni == 'bridge' else 'add-node-refresh-cluster-hosts') }}
{{ orch_fn('add-node-mark-complete', node, 'grains.setval', env, arg=['bootstrap_complete', True], req='add-node-verify-ready') }}
{{ orch_state('add-node-final-motd', node, ['motd'], env, req='add-node-mark-complete') }}
{% endif %}
