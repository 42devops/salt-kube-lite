{% set plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() %}

include:
  - kube-cni.cni
{% if plugin == "bridge" %}
  - kube-cni.bridge
{% elif plugin == "cilium" %}
  - kube-cni.cilium
{% endif %}
