{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kube-scheduler:hashes:' + arch, salt.caasp_pillar.get('kubernetes:lookup:kube-scheduler:hash', '')) -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}

kube-scheduler-package-download:
  file.managed:
    - name: /usr/local/bin/kube-scheduler
{%- if local_install %}
    - source: salt://kube-scheduler/files/kube-scheduler
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kube-scheduler
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - mode: '0755'

configure-kube-scheduler-yaml:
  file.managed:
    - name: /etc/kubernetes/config/kube-scheduler.yaml
    - source: salt://kube-scheduler/files/kube-scheduler.yaml.jinja
    - template: jinja
    - makedirs: True
    - mode: '0644'

configure-kube-scheduler-service:
  file.managed:
    - name: /etc/systemd/system/kube-scheduler.service
    - source: salt://kube-scheduler/files/service.kube-scheduler.conf.jinja
    - template: jinja

kube_scheduler_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube-scheduler-service

kube-scheduler_running:
  service.running:
    - name: kube-scheduler
    - enable: True
    - watch:
      - file: kube-scheduler-package-download
      - file: configure-kube-scheduler-yaml
      - file: configure-kube-scheduler-service
      - file: kube-scheduler-config
      - caasp_retriable: {{ pillar['ssl']['kube_scheduler_crt'] }}
    - require:
      - file: kube-scheduler-package-download
      - file: configure-kube-scheduler-yaml
      - file: configure-kube-scheduler-service
      - file: kube-scheduler-config
      - caasp_retriable: {{ pillar['ssl']['kube_scheduler_crt'] }}
      - cmd: kube_scheduler_systemd_reload
