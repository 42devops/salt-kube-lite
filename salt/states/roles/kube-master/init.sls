{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
include:
  - caserver.ca-cert
  - cert
  - kube-apiserver
  - kube-controller-manager
  - kube-scheduler
  - kube-addons
{% if cni_plugin == 'bridge' %}
  - kube-cni.bridge.routes
{% elif cni_plugin == 'cilium' %}
  - kube-cni.cilium.install
{% endif %}
  - kube-monitoring
