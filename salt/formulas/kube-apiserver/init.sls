include:
  - caserver.ca-cert
  - cert
  - .get-serviceaccount-key
  - kube-config

{% from '_macros/certs.jinja' import certs with context %}
{% from '_macros/kubectl.jinja' import kube_binary with context %}
{%- set netiface = grains.get('netiface', salt['pillar.get']('hw:netiface', 'eth1')) -%}
{%- set this_ip = grains['ip4_interfaces'][netiface][0] -%}
{%- set api_port = salt['pillar.get']('kubernetes:lookup:kube-apiserver:apiserver_port', '6443') -%}

{{ certs('kube-apiserver',
         pillar['ssl']['kube_apiserver_crt'],
         pillar['ssl']['kube_apiserver_key'],
         cn = 'kubernetes',
         o = 'Kubernetes',
         signing_policy = 'kube_master') }}

{{ kube_binary('kube-apiserver', 'kube_apiserver-package-download') }}

configure-kube_apiserver-service:
  file.managed:
    - name: /etc/systemd/system/kube-apiserver.service
    - source: salt://kube-apiserver/files/service.kube-apiserver.conf.jinja
    - template: jinja

kube_apiserver_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube_apiserver-service

configure_encryption_file:
  file.managed:
    - name: /var/lib/kubernetes/encryption-config.yaml
    - source: salt://kube-apiserver/files/encryption-config.yaml.jinja
    - template: jinja
    - mode: '0600'
    - makedirs: True

configure_audit_policy_file:
  file.managed:
    - name: /var/lib/kubernetes/audit-policy-minimal.yaml
    - source: salt://kube-apiserver/files/audit-policy-minimal.yaml.jinja
    - template: jinja
    - mode: '0644'
    - makedirs: True

kube_apiserver_running:
  service.running:
    - name: kube-apiserver
    - enable: True
    - watch:
      - file: kube_apiserver-package-download
      - file: configure-kube_apiserver-service
      - file: configure_encryption_file
      - file: configure_audit_policy_file
      - x509: {{ pillar['ssl']['kube_apiserver_crt'] }}
      - file: {{ pillar['paths']['service_account_key'] }}
      - file: {{ pillar['paths']['service_account_crt'] }}
    - require:
      - cmd: kube_apiserver_systemd_reload

kube-apiserver-wait-port-6443:
  cmd.run:
    - name: >-
        curl -fsS --max-time 5
        --cacert {{ pillar['ssl']['ca_file'] }}
        --cert {{ pillar['ssl']['kube_apiserver_crt'] }}
        --key {{ pillar['ssl']['kube_apiserver_key'] }}
        https://{{ this_ip }}:{{ api_port }}/livez
    - unless: >-
        curl -fsS --max-time 5
        --cacert {{ pillar['ssl']['ca_file'] }}
        --cert {{ pillar['ssl']['kube_apiserver_crt'] }}
        --key {{ pillar['ssl']['kube_apiserver_key'] }}
        https://{{ this_ip }}:{{ api_port }}/livez
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kube_apiserver_running
