# Day-2 serialized rolling upgrade orchestration
# Usage:
#   salt-run state.orchestrate orch.upgrade saltenv=local
#   salt-run state.orchestrate orch.upgrade saltenv=prod test=True

{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set cilium_kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set lb_mode = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set workers = salt['saltutil.runner']('mine.get', tgt='roles:kube-minion', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set primary_master = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set worker_list = workers.keys() | list | sort -%}
{%- set kubeconfig = '/var/lib/kubernetes/admin.kubeconfig' %}

set-update-in-progress:
  salt.function:
    - tgt: '*'
    - name: grains.setval
    - saltenv: {{ env }}
    - arg:
      - update_in_progress
      - true

upgrade-sync-all:
  salt.function:
    - tgt: '*'
    - name: saltutil.sync_all
    - saltenv: {{ env }}
    - kwarg:
        refresh: True
    - require:
      - salt: set-update-in-progress

upgrade-update-mine:
  salt.function:
    - tgt: '*'
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: upgrade-sync-all

pre-upgrade-etcd-backup:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'systemctl start etcd-backup.service'
    - require:
      - salt: upgrade-update-mine

upgrade-etcd-rolling:
  salt.state:
    - tgt: 'roles:etcd'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - etcd
    - require:
      - salt: pre-upgrade-etcd-backup

upgrade-control-plane-rolling:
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
      - kube-monitoring
    - require:
      - salt: upgrade-etcd-rolling

{%- set prev_worker_step = 'upgrade-control-plane-rolling' %}
{%- for worker in worker_list %}

cordon-drain-{{ worker }}:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'kubectl --kubeconfig={{ kubeconfig }} cordon {{ worker }} && kubectl --kubeconfig={{ kubeconfig }} drain {{ worker }} --ignore-daemonsets --delete-emptydir-data --force --timeout=300s'
    - require:
      - salt: {{ prev_worker_step }}

upgrade-worker-{{ worker }}:
  salt.state:
    - tgt: {{ worker }}
    - saltenv: {{ env }}
    - queue: True
    - timeout: 300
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
      - salt: cordon-drain-{{ worker }}

uncordon-verify-{{ worker }}:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'kubectl --kubeconfig={{ kubeconfig }} wait --for=condition=Ready node/{{ worker }} --timeout=180s && kubectl --kubeconfig={{ kubeconfig }} uncordon {{ worker }}'
    - require:
      - salt: upgrade-worker-{{ worker }}

{%- set prev_worker_step = 'uncordon-verify-' ~ worker %}
{%- endfor %}

upgrade-addons:
  salt.state:
    - tgt: {{ primary_master }}
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - kube-addons
      - kube-addons.coredns.deployment-wait
    - require:
      - salt: {{ prev_worker_step }}

clear-update-in-progress:
  salt.function:
    - tgt: '*'
    - name: grains.delval
    - saltenv: {{ env }}
    - arg:
      - update_in_progress
    - kwarg:
        destructive: True
    - require:
      - salt: upgrade-addons
