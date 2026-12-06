{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:hashes:' + arch, salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:hash', '')) -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}

kube_apiserver-package-download:
  file.managed:
    - name: /usr/local/bin/kube-apiserver
{%- if local_install %}
    - source: salt://kube-apiserver/files/kube-apiserver
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kube-apiserver
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - mode: '0755'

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
      - caasp_retriable: {{ pillar['ssl']['kube_apiserver_crt'] }}
      - file: {{ pillar['paths']['service_account_key'] }}
      - file: {{ pillar['paths']['service_account_crt'] }}
    - require:
      - file: kube_apiserver-package-download
      - file: configure-kube_apiserver-service
      - file: configure_encryption_file
      - file: configure_audit_policy_file
      - cmd: kube_apiserver_systemd_reload
      - caasp_retriable: {{ pillar['ssl']['kube_apiserver_crt'] }}
      - file: {{ pillar['paths']['service_account_key'] }}
      - file: {{ pillar['paths']['service_account_crt'] }}
