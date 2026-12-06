# Day-2 safe node removal orchestration (drain, stop services, etcd member remove, delete node & Salt key)
# Usage:
#   salt-run state.orchestrate orch.remove-node saltenv=local pillar='{"node": "minion02"}'

{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set node = pillar.get('node', '') -%}
{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set masters = salt['saltutil.runner']('mine.get', tgt='roles:kube-master', fun='network.ip_addrs', tgt_type='grain') or {} -%}
{%- set primary_master = (masters.keys() | list | sort)[0] if masters else 'salt' -%}
{%- set kubeconfig = '/var/lib/kubernetes/admin.kubeconfig' -%}

{% if not node %}
missing-node-pillar:
  test.fail_without_changes:
    - comment: "Required pillar 'node' not set. Example: salt-run state.orchestrate orch.remove-node pillar='{\"node\": \"minion02\"}'"
{% elif node == primary_master and (masters | length) <= 1 %}
refuse-remove-sole-master:
  test.fail_without_changes:
    - comment: "Refusing to remove sole control-plane node '{{ node }}'."
{% else %}

remove-node-mark-flag:
  salt.function:
    - tgt: {{ node }}
    - name: grains.setval
    - saltenv: {{ env }}
    - arg:
      - removal_in_progress
      - true

remove-node-drain:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig={{ kubeconfig }} cordon {{ node }} && kubectl --kubeconfig={{ kubeconfig }} drain {{ node }} --ignore-daemonsets --delete-emptydir-data --force --timeout=300s'
    - require:
      - salt: remove-node-mark-flag

remove-node-stop-services:
  salt.function:
    - tgt: {{ node }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'systemctl disable --now kubelet kube-proxy kube-apiserver-lb containerd etcd 2>/dev/null || true'
    - require:
      - salt: remove-node-drain

remove-node-etcd-member:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - |
        set -euo pipefail
        export PATH="/usr/local/bin:${PATH}"
        if [ -f /etc/sysconfig/etcdctl ]; then
          set -a; . /etc/sysconfig/etcdctl; set +a
          mid=$(etcdctl member list | awk -F, '$3 ~ / {{ node }}$/ {print $1}')
          if [ -n "$mid" ]; then etcdctl member remove "$mid"; fi
        fi
    - require:
      - salt: remove-node-stop-services

remove-node-kubectl-delete:
  salt.function:
    - tgt: {{ primary_master }}
    - name: cmd.shell
    - saltenv: {{ env }}
    - kwarg:
        shell: /bin/bash
    - arg:
      - 'set -euo pipefail; export PATH="/usr/local/bin:${PATH}"; kubectl --kubeconfig={{ kubeconfig }} delete node {{ node }} --ignore-not-found=true'
    - require:
      - salt: remove-node-etcd-member

remove-node-delete-salt-key:
  salt.wheel:
    - name: key.delete
    - match: {{ node }}
    - require:
      - salt: remove-node-kubectl-delete

remove-node-flush-mine-cache:
  salt.function:
    - tgt: 'roles:salt'
    - tgt_type: grain
    - name: cmd.shell
    - saltenv: {{ env }}
    - arg:
      - 'rm -rf "/var/cache/salt/master/minions/{{ node }}"'
    - require:
      - salt: remove-node-delete-salt-key

remove-node-refresh-hosts:
  salt.state:
    - tgt: '*'
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - etc-hosts
      - motd
    - require:
      - salt: remove-node-flush-mine-cache

{% if cni_plugin == 'bridge' %}
remove-node-refresh-routes:
  salt.state:
    - tgt: 'roles:(kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - kube-cni.bridge.routes
    - require:
      - salt: remove-node-refresh-hosts
{% endif %}

{% endif %}
