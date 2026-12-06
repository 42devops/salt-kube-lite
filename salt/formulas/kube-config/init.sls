include:
  - cert.require
  - caserver.ca-cert
  - kubectl

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('kubectl',
         pillar['ssl']['kubectl_crt'],
         pillar['ssl']['kubectl_key'],
         cn = 'admin',
         o = 'system:masters',
         signing_policy = 'kube_master') }}

{{ pillar['paths']['kubeconfig'] }}:
  file.managed:
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - x509: {{ pillar['ssl']['kubectl_crt'] }}
    - defaults:
        user: 'admin'
        client_certificate: {{ pillar['ssl']['kubectl_crt'] }}
        client_key: {{ pillar['ssl']['kubectl_key'] }}

/root/.kube/config:
  file.symlink:
    - target: {{ pillar['paths']['kubeconfig'] }}
    - force: True
    - makedirs: True
    - require:
      - file: {{ pillar['paths']['kubeconfig'] }}
