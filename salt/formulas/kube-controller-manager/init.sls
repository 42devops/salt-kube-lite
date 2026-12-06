include:
  - caserver.ca-cert
  - cert
  - kube-apiserver.get-serviceaccount-key
  - .install

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('kube-controller-manager',
         pillar['ssl']['kube_controller_manager_crt'],
         pillar['ssl']['kube_controller_manager_key'],
         cn = 'system:kube-controller-manager',
         o = 'system:kube-controller-manager',
         signing_policy = 'kube_master') }}

kube-controller-manager-config:
  file.managed:
    - name: {{ pillar['paths']['kube_controller_manager_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - caasp_retriable: {{ pillar['ssl']['kube_controller_manager_crt'] }}
    - defaults:
        user: 'system:kube-controller-manager'
        client_certificate: {{ pillar['ssl']['kube_controller_manager_crt'] }}
        client_key: {{ pillar['ssl']['kube_controller_manager_key'] }}
