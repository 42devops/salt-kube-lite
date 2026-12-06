{% from '_macros/kubectl.jinja' import orch_state, orch_fn, etcd_health_gate with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set force = pillar.get('force', False) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set pm = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kc = '/var/lib/kubernetes/admin.kubeconfig' -%}
{%- set bash = {'shell': '/bin/bash'} -%}

{{ etcd_health_gate('pre-rotate-etcd-health', env) }}
{{ orch_fn('rotate-sync-mine', 'roles:ca', 'mine.update', env, tgt_type='grain', req='pre-rotate-etcd-health') }}
{% if force %}
{{ orch_fn('force-clear-leaf-certs', 'roles:(etcd|kube-master|kube-minion)', 'cmd.shell', env, tgt_type='grain_pcre', arg=['rm -f /etc/pki/minion.crt /etc/pki/kube-apiserver.crt /etc/pki/kube-controller-manager.crt /etc/pki/kube-scheduler.crt /etc/pki/kubectl-client-cert.crt /etc/pki/kubelet.crt /etc/pki/kube-proxy.crt'], req='rotate-sync-mine') }}
{% endif %}
{{ orch_state('rotate-node-certs', 'roles:(etcd|kube-master|kube-minion)', ['caserver.ca-cert', 'cert'], env, tgt_type='grain_pcre', batch=1, req='force-clear-leaf-certs' if force else 'rotate-sync-mine') }}
{{ orch_fn('rotate-etcd-reload', 'roles:etcd', 'cmd.shell', env, tgt_type='grain', batch=1, timeout=120, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; systemctl restart etcd && set -a && . /etc/sysconfig/etcdctl && set +a && etcdctl endpoint health'], req='rotate-node-certs') }}
{{ orch_state('rotate-control-plane-certs', 'roles:kube-master', ['kube-apiserver', 'kube-controller-manager', 'kube-scheduler', 'kube-config'], env, tgt_type='grain', batch=1, timeout=300, req='rotate-etcd-reload') }}
{{ orch_state('rotate-worker-certs', 'roles:kube-minion', ['kubelet', 'kube-proxy'], env, tgt_type='grain', batch=1, timeout=300, req='rotate-control-plane-certs') }}
{{ orch_fn('verify-post-rotation-health', pm, 'cmd.shell', env, kwarg=bash, arg=['set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig=' ~ kc ~ ' get nodes -o wide && kubectl --kubeconfig=' ~ kc ~ ' -n kube-system rollout status deployment/coredns --timeout=120s'], req='rotate-worker-certs') }}
