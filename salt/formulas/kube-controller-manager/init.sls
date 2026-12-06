include:
  - caserver.ca-cert
  - cert
  - kube-apiserver.get-serviceaccount-key

{% from '_macros/certs.jinja' import certs with context %}
{% from '_macros/kubectl.jinja' import kube_binary with context %}

{{ certs('kube-controller-manager',
         pillar['ssl']['kube_controller_manager_crt'],
         pillar['ssl']['kube_controller_manager_key'],
         cn = 'system:kube-controller-manager',
         o = 'system:kube-controller-manager',
         signing_policy = 'kube_master') }}

{{ kube_binary('kube-controller-manager') }}

kube-controller-manager-config:
  file.managed:
    - name: {{ pillar['paths']['kube_controller_manager_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - x509: {{ pillar['ssl']['kube_controller_manager_crt'] }}
    - defaults:
        user: 'system:kube-controller-manager'
        client_certificate: {{ pillar['ssl']['kube_controller_manager_crt'] }}
        client_key: {{ pillar['ssl']['kube_controller_manager_key'] }}

configure-kube-controller-manager-service:
  file.managed:
    - name: /etc/systemd/system/kube-controller-manager.service
    - source: salt://kube-controller-manager/files/service.kube-controller-manager.conf.jinja
    - template: jinja

kube_controller_manager_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube-controller-manager-service

kube-controller-manager_running:
  service.running:
    - name: kube-controller-manager
    - enable: True
    - watch:
      - file: kube-controller-manager-package-download
      - file: configure-kube-controller-manager-service
      - file: kube-controller-manager-config
      - file: {{ pillar['paths']['service_account_key'] }}
      - x509: {{ pillar['ssl']['kube_controller_manager_crt'] }}
    - require:
      - cmd: kube_controller_manager_systemd_reload
