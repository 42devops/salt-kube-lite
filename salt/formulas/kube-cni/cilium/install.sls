include:
  - kube-config

{% if 'kube-master' in salt['grains.get']('roles', []) %}
{% if salt['pillar.get']('cni:plugin', 'bridge').lower() == 'cilium' %}
{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set cilium_version = salt['pillar.get']('cni:cilium:version', '1.16.5') -%}
{%- set cilium_cli_version = salt['pillar.get']('cni:cilium:cli_version', 'v0.16.22') -%}
{%- set kpr = salt['pillar.get']('cni:cilium:kube_proxy_replacement', False) -%}
{%- set hubble = salt['pillar.get']('cni:cilium:hubble_enabled', False) -%}
{%- set cluster_cidr = salt.caasp_pillar.get('kubernetes:lookup:kube-controller-manager:cluster_cidr', '10.200.0.0/16') -%}
{%- set api_host = salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:PUBLIC_ADDRESS', '127.0.0.1') -%}
{%- set api_port = salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:apiserver_port', '6443') -%}

install-cilium-cli:
  cmd.run:
    - shell: /bin/bash
    - name: >-
        set -euo pipefail;
        curl -fsSL "https://github.com/cilium/cilium-cli/releases/download/{{ cilium_cli_version }}/cilium-linux-{{ arch }}.tar.gz"
        -o /tmp/cilium-linux-{{ arch }}.tar.gz &&
        tar -xzf /tmp/cilium-linux-{{ arch }}.tar.gz -C /usr/local/bin cilium &&
        chmod 0755 /usr/local/bin/cilium &&
        rm -f /tmp/cilium-linux-{{ arch }}.tar.gz
    - creates: /usr/local/bin/cilium

install-cilium-cni:
  cmd.run:
    - shell: /bin/bash
    - env:
      - KUBECONFIG: {{ pillar['paths']['kubeconfig'] }}
    - name: >-
        cilium install
        --version {{ cilium_version }}
        --set ipam.operator.clusterPoolIPv4PodCIDRList={{ cluster_cidr }}
        --set kubeProxyReplacement={{ 'true' if kpr else 'false' }}
        {%- if kpr %}
        --set k8sServiceHost={{ api_host }}
        --set k8sServicePort={{ api_port }}
        {%- endif %}
        {%- if hubble %}
        --set hubble.enabled=true
        --set hubble.relay.enabled=true
        {%- endif %}
        --wait
    - unless: kubectl --kubeconfig={{ pillar['paths']['kubeconfig'] }} -n kube-system get daemonset cilium
    - require:
      - cmd: install-cilium-cli
      - file: {{ pillar['paths']['kubeconfig'] }}

{% else %}
cilium-not-enabled:
  cmd.run:
    - name: 'echo "Cilium CNI not enabled (active_plugin={{ salt["pillar.get"]("cni:plugin", "bridge") }})"'
{% endif %}
{% endif %}
