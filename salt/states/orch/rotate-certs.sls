# Day-2 certificate renewal and rolling rotation orchestration
# Renews any leaf certificate within `certificate_information:days_remaining` (default 90d),
# or forces immediate rotation when invoked with `pillar='{"force": true}'`.
#
# Usage:
#   salt-run state.orchestrate orch.rotate-certs saltenv=local
#   salt-run state.orchestrate orch.rotate-certs saltenv=local pillar='{"force": true}'

{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set force_rotate = pillar.get('force', False) -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set primary_master = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kubeconfig = '/var/lib/kubernetes/admin.kubeconfig' %}

pre-rotate-etcd-health:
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

rotate-sync-mine:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: pre-rotate-etcd-health

{% if force_rotate %}
force-clear-leaf-certs:
  salt.function:
    - tgt: 'roles:(etcd|kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'rm -f /etc/pki/minion.crt /etc/pki/kube-apiserver.crt /etc/pki/kube-controller-manager.crt /etc/pki/kube-scheduler.crt /etc/pki/kubectl-client-cert.crt /etc/pki/kubelet.crt /etc/pki/kube-proxy.crt'
    - require:
      - salt: rotate-sync-mine
{% endif %}

rotate-node-certs:
  salt.state:
    - tgt: 'roles:(etcd|kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - sls:
      - caserver.ca-cert
      - cert
    - require:
      - salt: {{ 'force-clear-leaf-certs' if force_rotate else 'rotate-sync-mine' }}

rotate-etcd-reload:
  salt.function:
    - tgt: 'roles:etcd'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - batch: 1
    - timeout: 120
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; systemctl restart etcd && set -a && . /etc/sysconfig/etcdctl && set +a && etcdctl endpoint health'
    - require:
      - salt: rotate-node-certs

rotate-control-plane-certs:
  salt.state:
    - tgt: 'roles:kube-master'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - kube-apiserver
      - kube-controller-manager
      - kube-scheduler
      - kube-config
    - require:
      - salt: rotate-etcd-reload

rotate-worker-certs:
  salt.state:
    - tgt: 'roles:kube-minion'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - kubelet
      - kube-proxy
    - require:
      - salt: rotate-control-plane-certs

verify-post-rotation-health:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig={{ kubeconfig }} get nodes -o wide && kubectl --kubeconfig={{ kubeconfig }} -n kube-system rollout status deployment/coredns --timeout=120s'
    - require:
      - salt: rotate-worker-certs
