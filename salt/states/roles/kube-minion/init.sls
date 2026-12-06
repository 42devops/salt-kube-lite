{%- set lb_mode = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- set cni_plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- set cilium_kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
include:
  - swap.disable
  - caserver.ca-cert
{% if lb_mode == 'local' %}
  - kube-apiserver-lb
{% endif %}
  - kube-cni
  - containerd
  - cert
  - kubelet
{% if not (cni_plugin == 'cilium' and cilium_kpr) %}
  - kube-proxy
{% endif %}
