{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = "https://github.com/etcd-io/etcd/releases/download" -%}
{%- set etcd_package = salt.caasp_pillar.get('etcd:pkg', 'etcd') -%}
{%- set etcd_version = salt.caasp_pillar.get('etcd:version') -%}
{%- set etcd_hash = salt.caasp_pillar.get('etcd:hashes:' + arch, salt.caasp_pillar.get('etcd:hash', '')) -%}
{%- set etcd_datadir = salt.caasp_pillar.get('etcd:data_dir', '/var/lib/etcd') -%}
{%- set local_install = salt.caasp_pillar.get('etcd:local_install', True) -%}
{%- set tarball_name = etcd_package + '-' + etcd_version + '-linux-' + arch + '.tar.gz' -%}
{%- set extract_dir = etcd_package + '-' + etcd_version + '-linux-' + arch -%}

etcd_group_user:
  group.present:
    - name: etcd
    - system: True
  user.present:
    - name: etcd
    - createhome: False
    - groups:
      - etcd
    - require:
      - group: etcd

etcd_package_download:
  file.managed:
    - name: /tmp/{{ tarball_name }}
{%- if local_install %}
    - source: salt://etcd/files/{{ tarball_name }}
{%- else %}
    - source: {{ package_url }}/{{ etcd_version }}/{{ tarball_name }}
{%- endif %}
{%- if etcd_hash %}
    - source_hash: sha256={{ etcd_hash }}
{%- endif %}

etcd_package_install:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        rm -rf /tmp/{{ extract_dir }}
        tar xzf /tmp/{{ tarball_name }} -C /tmp
        install -m 0755 /tmp/{{ extract_dir }}/etcd /usr/local/bin/etcd
        install -m 0755 /tmp/{{ extract_dir }}/etcdctl /usr/local/bin/etcdctl
        rm -rf /tmp/{{ extract_dir }}
    - unless: test -x /usr/local/bin/etcd && test -x /usr/local/bin/etcdctl && /usr/local/bin/etcd --version | grep -q "{{ etcd_version | replace('v', '') }}"
    - require:
      - file: etcd_package_download

etcd_data_path:
  file.directory:
    - name: {{ etcd_datadir }}
    - makedirs: True
    - dir_mode: '0700'
    - file_mode: '0700'
    - user: etcd
    - group: etcd
    - require:
      - group: etcd
      - user: etcd

configure_etcd_service:
  file.managed:
    - name: /etc/systemd/system/etcd.service
    - source: salt://etcd/files/service.etcd.conf.jinja
    - template: jinja

etcd_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure_etcd_service

etcd_running:
  service.running:
    - name: etcd
    - enable: True
    - watch:
      - file: configure_etcd_service
      - cmd: etcd_package_install
    - require:
      - file: configure_etcd_service
      - file: etcd_data_path
      - cmd: etcd_package_install
      - cmd: etcd_systemd_reload
