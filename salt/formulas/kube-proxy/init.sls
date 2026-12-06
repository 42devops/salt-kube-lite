include:
  - cert.require

{% from '_macros/certs.jinja' import certs with context %}
{% from '_macros/kubectl.jinja' import kube_binary with context %}
{%- set proxy_mode = salt['pillar.get']('kubernetes:lookup:kube-proxy:mode', 'iptables') -%}

{{ certs('kube-proxy',
         pillar['ssl']['kube_proxy_crt'],
         pillar['ssl']['kube_proxy_key'],
         cn = 'system:kube-proxy',
         o = 'system:node-proxier',
         signing_policy = 'kube_proxy') }}

{%- if proxy_mode == 'ipvs' %}
kube-proxy-ipvs-modules-file:
  file.managed:
    - name: /etc/modules-load.d/k8s-ipvs.conf
    - mode: '0644'
    - makedirs: True
    - contents: |
        ip_vs
        ip_vs_rr
        ip_vs_wrr
        ip_vs_sh
        nf_conntrack

kube-proxy-ipvs-modprobe:
  cmd.run:
    - name: 'for m in ip_vs ip_vs_rr ip_vs_wrr ip_vs_sh nf_conntrack; do modprobe "$m" || true; done'
    - onchanges:
      - file: kube-proxy-ipvs-modules-file
{%- endif %}

{{ kube_binary('kube-proxy') }}

{{ pillar['paths']['kube_proxy_config'] }}:
  file.managed:
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - x509: {{ pillar['ssl']['kube_proxy_crt'] }}
    - defaults:
        user: 'system:kube-proxy'
        client_certificate: {{ pillar['ssl']['kube_proxy_crt'] }}
        client_key: {{ pillar['ssl']['kube_proxy_key'] }}

configure_proxy-kubeconfig:
  file.managed:
    - name: /var/lib/kube-proxy/kube-proxy-config.yaml
    - source: salt://kube-proxy/files/kube-proxy-config.yaml.jinja
    - template: jinja
    - makedirs: True
    - mode: '0644'

configure-kube-proxy-service:
  file.managed:
    - name: /etc/systemd/system/kube-proxy.service
    - contents: |
        [Unit]
        Description=Kubernetes Kube Proxy
        After=network-online.target
        Wants=network-online.target
        [Service]
        ExecStart=/usr/local/bin/kube-proxy --config=/var/lib/kube-proxy/kube-proxy-config.yaml
        Restart=always
        RestartSec=5
        LimitNOFILE=1048576
        OOMScoreAdjust=-999
        [Install]
        WantedBy=multi-user.target

kube_proxy_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube-proxy-service

kube-proxy_running:
  service.running:
    - name: kube-proxy
    - enable: True
    - watch:
      - file: kube-proxy-package-download
      - file: configure-kube-proxy-service
      - file: configure_proxy-kubeconfig
      - file: {{ pillar['paths']['kube_proxy_config'] }}
      - x509: {{ pillar['ssl']['kube_proxy_crt'] }}
    - require:
      - cmd: kube_proxy_systemd_reload
