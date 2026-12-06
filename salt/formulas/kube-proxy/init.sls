include:
  - cert.require
  - .install

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('kube-proxy',
         pillar['ssl']['kube_proxy_crt'],
         pillar['ssl']['kube_proxy_key'],
         cn = 'system:kube-proxy',
         o = 'system:node-proxier',
         signing_policy = 'kube_proxy') }}

{{ pillar['paths']['kube_proxy_config'] }}:
  file.managed:
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - caasp_retriable: {{ pillar['ssl']['kube_proxy_crt'] }}
    - defaults:
        user: 'system:kube-proxy'
        client_certificate: {{ pillar['ssl']['kube_proxy_crt'] }}
        client_key: {{ pillar['ssl']['kube_proxy_key'] }}

kube-proxy_running:
  service.running:
    - name: kube-proxy
    - enable: True
    - watch:
      - file: kube-proxy-package-download
      - file: configure-kube-proxy-service
      - file: configure_proxy-kubeconfig
      - file: {{ pillar['paths']['kube_proxy_config'] }}
      - caasp_retriable: {{ pillar['ssl']['kube_proxy_crt'] }}
    - require:
      - file: kube-proxy-package-download
      - file: configure-kube-proxy-service
      - file: configure_proxy-kubeconfig
      - file: {{ pillar['paths']['kube_proxy_config'] }}
      - caasp_retriable: {{ pillar['ssl']['kube_proxy_crt'] }}
      - cmd: kube_proxy_systemd_reload
