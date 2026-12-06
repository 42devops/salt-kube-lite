{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kube-controller-manager:hashes:' + arch, salt.caasp_pillar.get('kubernetes:lookup:kube-controller-manager:hash', '')) -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}

kube-controller-manager-package-download:
  file.managed:
    - name: /usr/local/bin/kube-controller-manager
{%- if local_install %}
    - source: salt://kube-controller-manager/files/kube-controller-manager
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kube-controller-manager
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - mode: '0755'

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
      - caasp_retriable: {{ pillar['ssl']['kube_controller_manager_crt'] }}
    - require:
      - file: kube-controller-manager-package-download
      - file: configure-kube-controller-manager-service
      - file: kube-controller-manager-config
      - file: {{ pillar['paths']['service_account_key'] }}
      - caasp_retriable: {{ pillar['ssl']['kube_controller_manager_crt'] }}
      - cmd: kube_controller_manager_systemd_reload
