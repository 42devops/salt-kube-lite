{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kube-proxy:hashes:' + arch, salt.caasp_pillar.get('kubernetes:lookup:kube-proxy:hash', '')) -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}
{%- set proxy_mode = salt.caasp_pillar.get('kubernetes:lookup:kube-proxy:mode', 'iptables') -%}

{%- if proxy_mode == 'ipvs' %}
kube-proxy-ipvs-modules-file:
  file.managed:
    - name: /etc/modules-load.d/k8s-ipvs.conf
    - contents: |
        ip_vs
        ip_vs_rr
        ip_vs_wrr
        ip_vs_sh
        nf_conntrack
    - mode: '0644'
    - makedirs: True

kube-proxy-ipvs-modprobe:
  cmd.run:
    - name: |
        for m in ip_vs ip_vs_rr ip_vs_wrr ip_vs_sh nf_conntrack; do
          modprobe "$m" || true
        done
    - onchanges:
      - file: kube-proxy-ipvs-modules-file
{%- endif %}

kube-proxy-package-download:
  file.managed:
    - name: /usr/local/bin/kube-proxy
{%- if local_install %}
    - source: salt://kube-proxy/files/kube-proxy
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kube-proxy
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - mode: '0755'

configure-kube-proxy-service:
  file.managed:
    - name: /etc/systemd/system/kube-proxy.service
    - source: salt://kube-proxy/files/service.kube-proxy.conf.jinja
    - template: jinja

kube_proxy_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube-proxy-service

configure_proxy-kubeconfig:
  file.managed:
    - name: /var/lib/kube-proxy/kube-proxy-config.yaml
    - source: salt://kube-proxy/files/kube-proxy-config.yaml.jinja
    - template: jinja
    - makedirs: True
    - mode: '0644'
