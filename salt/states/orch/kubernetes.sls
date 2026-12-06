{%- set env = saltenv | default(pillar.get('saltenv', 'local')) %}
{%- set default_batch = 5 %}
{%- set num_etcd_members = 3 %}
{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() %}
{%- set cilium_kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) %}
{%- set lb_mode = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') %}

# Mark cluster nodes with bootstrap_in_progress
set-bootstrap-in-progress-flag:
  salt.function:
    - tgt: 'roles:(ca|salt|kube-master|kube-minion|etcd)'
    - tgt_type: grain_pcre
    - name: grains.setval
    - saltenv: {{ env }}
    - arg:
      - bootstrap_in_progress
      - true

# Sync custom modules/states/grains/utils and refresh pillar & grains in one call
sync-all-nodes:
  salt.function:
    - tgt: '*'
    - name: saltutil.sync_all
    - saltenv: {{ env }}
    - kwarg:
        refresh: True
    - require:
      - salt: set-bootstrap-in-progress-flag

# Populate initial Salt mine (node IPs and grains)
update-mine-initial:
  salt.function:
    - tgt: '*'
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: sync-all-nodes

# Base OS packages, sysctl, /etc/hosts, and chrony NTP across all nodes
base-setup:
  salt.state:
    - tgt: '*'
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - packages
      - sysctl
      - etc-hosts
      - chrony
    - require:
      - salt: update-mine-initial

# Bootstrap root CA and service-account keypair on CA node
ca-setup:
  salt.state:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - caserver
    - require:
      - salt: base-setup

# Publish CA and SA PEMs to Salt mine (only CA node needs to push)
update-mine-ca:
  salt.function:
    - tgt: 'roles:ca'
    - tgt_type: grain
    - name: mine.update
    - saltenv: {{ env }}
    - require:
      - salt: ca-setup

# Distribute CA trust anchor and issue node TLS certs
cert-setup:
  salt.state:
    - tgt: 'roles:(etcd|kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - caserver.ca-cert
      - cert
    - require:
      - salt: update-mine-ca

# Bootstrap TLS-secured etcd cluster
etcd-setup:
  salt.state:
    - tgt: 'roles:etcd'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: {{ num_etcd_members }}
    - queue: True
    - timeout: 300
    - sls:
      - etcd
    - require:
      - salt: cert-setup

# Bootstrap Kubernetes control plane services serially (avoids CA peer-sign and ZeroMQ fileserver contention in HA)
kube-master-setup:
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
      - salt: etcd-setup

# Bootstrap Kubernetes worker nodes (local L4 HA proxy, containerd, CNI, kubelet, kube-proxy)
kube-minion-setup:
  salt.state:
    - tgt: 'roles:kube-minion'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: {{ default_batch }}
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
      - salt: kube-master-setup

{% if cni_plugin == 'bridge' %}
# Install persistent inter-node Pod CIDR static routes
pod-routes-setup:
  salt.state:
    - tgt: 'roles:(kube-master|kube-minion)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - kube-cni.bridge.routes
    - require:
      - salt: kube-minion-setup
{% endif %}

# Apply cluster RBAC, CoreDNS, and optional Cilium addons serially across masters (multi-master safe)
services-setup:
  salt.state:
    - tgt: 'roles:kube-master'
    - tgt_type: grain
    - saltenv: {{ env }}
    - batch: 1
    - queue: True
    - timeout: 300
    - sls:
      - kube-addons
{% if cni_plugin == 'cilium' %}
      - kube-cni.cilium.install
{% endif %}
    - require:
      - salt: kube-minion-setup
{% if cni_plugin == 'bridge' %}
      - salt: pod-routes-setup
{% endif %}

# Wait for CoreDNS rollout to complete (read-only wait; avoid batch timeout on cold image pull)
super-master-wait-for-services:
  salt.state:
    - tgt: 'roles:kube-master'
    - tgt_type: grain
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - kube-addons.coredns.deployment-wait
    - require:
      - salt: services-setup

# Mark bootstrap complete
set-bootstrap-complete-flag:
  salt.function:
    - tgt: 'bootstrap_in_progress:true'
    - tgt_type: grain
    - saltenv: {{ env }}
    - name: grains.setval
    - arg:
      - bootstrap_complete
      - true
    - require:
      - salt: super-master-wait-for-services

# Clear transient bootstrap_in_progress flag
clear-bootstrap-in-progress-flag:
  salt.function:
    - tgt: 'bootstrap_in_progress:true'
    - tgt_type: grain
    - saltenv: {{ env }}
    - name: grains.delval
    - arg:
      - bootstrap_in_progress
    - kwarg:
        destructive: True
    - require:
      - salt: set-bootstrap-complete-flag

# Render final MOTD with READY status and live Salt Mine cluster topology
refresh-motd:
  salt.state:
    - tgt: 'roles:(ca|salt|kube-master|kube-minion|etcd)'
    - tgt_type: grain_pcre
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - motd
    - require:
      - salt: clear-bootstrap-in-progress-flag
