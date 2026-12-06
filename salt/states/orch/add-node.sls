# Day-2 worker node scale-out orchestration
# Usage:
#   salt-run state.orchestrate orch.add-node saltenv=local pillar='{"node": "minion03"}'

{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set node = pillar.get('node', '') -%}
{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set cilium_kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set lb_mode = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set primary_master = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kubeconfig = '/var/lib/kubernetes/admin.kubeconfig' -%}

{% if not node %}
missing-node-pillar:
  test.fail_without_changes:
    - comment: "Required pillar 'node' not set. Example: salt-run state.orchestrate orch.add-node pillar='{\"node\": \"minion03\"}'"
{% else %}

add-node-sync:
  salt.function:
    - tgt: {{ node }}
    - name: saltutil.sync_all
    - saltenv: {{ env }}
    - kwarg:
        refresh: True

add-node-mine:
  salt.function:
    - tgt: {{ node }}
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: add-node-sync

add-node-base:
  salt.state:
    - tgt: {{ node }}
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - packages
      - sysctl
      - etc-hosts
      - chrony
    - require:
      - salt: add-node-mine

add-node-certs:
  salt.state:
    - tgt: {{ node }}
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - caserver.ca-cert
      - cert
    - require:
      - salt: add-node-base

add-node-worker:
  salt.state:
    - tgt: {{ node }}
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - swap.disable
{% if lb_mode == 'local' %}
      - kube-apiserver-lb
{% endif %}
      - kube-cni
      - containerd
      - kubelet
{% if not (cni_plugin == 'cilium' and cilium_kpr) %}
      - kube-proxy
{% endif %}
    - require:
      - salt: add-node-certs

add-node-refresh-cluster-hosts:
  salt.state:
    - tgt: '*'
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - etc-hosts
      - motd
    - require:
      - salt: add-node-worker

{% if cni_plugin == 'bridge' %}
add-node-refresh-pod-routes:
  salt.state:
    - tgt: 'roles:(kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - kube-cni.bridge.routes
    - require:
      - salt: add-node-refresh-cluster-hosts
{% endif %}

add-node-verify-ready:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig={{ kubeconfig }} wait --for=condition=Ready node/{{ node }} --timeout=180s'
    - require:
      - salt: {{ 'add-node-refresh-pod-routes' if cni_plugin == 'bridge' else 'add-node-refresh-cluster-hosts' }}

add-node-mark-complete:
  salt.function:
    - tgt: {{ node }}
    - name: grains.setval
    - saltenv: {{ env }}
    - arg:
      - bootstrap_complete
      - true
    - require:
      - salt: add-node-verify-ready

add-node-final-motd:
  salt.state:
    - tgt: {{ node }}
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - motd
    - require:
      - salt: add-node-mark-complete

{% endif %}
