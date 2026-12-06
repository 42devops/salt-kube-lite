{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set etcd_package = salt['pillar.get']('etcd:pkg', 'etcd') -%}
{%- set etcd_version = salt['pillar.get']('etcd:version') -%}
{%- set etcd_hash = salt['pillar.get']('etcd:hashes:' + arch, salt['pillar.get']('etcd:hash', '')) -%}
{%- set etcd_datadir = salt['pillar.get']('etcd:data_dir', '/var/lib/etcd') -%}
{%- set local_install = salt['pillar.get']('etcd:local_install', True) -%}
{%- set tarball_name = etcd_package + '-' + etcd_version + '-linux-' + arch + '.tar.gz' -%}
{%- set extract_dir = etcd_package + '-' + etcd_version + '-linux-' + arch -%}
{%- set backup_schedule = salt['pillar.get']('etcd:backup_schedule', '*-*-* 02:00:00') -%}
{%- set backup_delay = salt['pillar.get']('etcd:backup_randomized_delay', '10m') -%}
{%- set defrag_schedule = salt['pillar.get']('etcd:defrag_schedule', 'Sun *-*-* 03:00:00') -%}
{%- set defrag_delay = salt['pillar.get']('etcd:defrag_randomized_delay', '30m') -%}
{%- set cluster_ep = [] -%}
{%- for _, addr in salt['mine.get']('roles:etcd', 'network.ip_addrs', tgt_type='grain').items() | sort -%}
  {%- if addr %}{% do cluster_ep.append("https://" + addr[0] + ":2379") %}{% endif -%}
{%- endfor -%}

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
    - source: {{ ('salt://etcd/files/' + tarball_name) if local_install else ('https://github.com/etcd-io/etcd/releases/download/' + etcd_version + '/' + tarball_name) }}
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
        install -m 0755 /tmp/{{ extract_dir }}/etcd /tmp/{{ extract_dir }}/etcdctl /usr/local/bin/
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
      - user: etcd

{% if cluster_ep %}
configure_etcd_service:
  file.managed:
    - name: /etc/systemd/system/etcd.service
    - source: salt://etcd/files/service.etcd.conf.jinja
    - template: jinja

/etc/sysconfig/etcdctl:
  file.managed:
    - user: etcd
    - group: etcd
    - mode: '0644'
    - makedirs: True
    - contents: |
        ETCDCTL_ENDPOINTS="{{ cluster_ep | join(',') }}"
        ETCDCTL_CACERT={{ pillar['ssl']['ca_file'] }}
        ETCDCTL_CERT={{ pillar['ssl']['crt_file'] }}
        ETCDCTL_KEY={{ pillar['ssl']['key_file'] }}
    - require:
      - cmd: etcd_package_install
      - user: etcd
{% endif %}

{% for script in ('etcd-backup.sh', 'etcd-restore-verify.sh') %}
/usr/local/bin/{{ script }}:
  file.managed:
    - source: salt://etcd/files/{{ script }}.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0750'
    - require:
      - cmd: etcd_package_install
{% endfor %}

/etc/systemd/system/etcd-backup.service:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Local etcd snapshot backup and verification
        After=etcd.service
        Requires=etcd.service

        [Service]
        Type=oneshot
        ExecStart=/usr/local/bin/etcd-backup.sh

/etc/systemd/system/etcd-backup.timer:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Daily etcd snapshot backup timer

        [Timer]
        OnCalendar={{ backup_schedule }}
        RandomizedDelaySec={{ backup_delay }}
        Persistent=true

        [Install]
        WantedBy=timers.target

/etc/systemd/system/etcd-defrag.service:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Defragment local etcd member backend database
        After=etcd.service
        Requires=etcd.service

        [Service]
        Type=oneshot
        ExecStart=/usr/local/bin/etcdctl --endpoints=https://127.0.0.1:2379 --cacert={{ pillar['ssl']['ca_file'] }} --cert={{ pillar['ssl']['crt_file'] }} --key={{ pillar['ssl']['key_file'] }} --command-timeout=30s defrag

/etc/systemd/system/etcd-defrag.timer:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Staggered weekly local etcd defragmentation timer

        [Timer]
        OnCalendar={{ defrag_schedule }}
        RandomizedDelaySec={{ defrag_delay }}
        Persistent=true

        [Install]
        WantedBy=timers.target

etcd_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
{%- if cluster_ep %}
      - file: configure_etcd_service
{%- endif %}
      - file: /etc/systemd/system/etcd-backup.service
      - file: /etc/systemd/system/etcd-backup.timer
      - file: /etc/systemd/system/etcd-defrag.service
      - file: /etc/systemd/system/etcd-defrag.timer

etcd_running:
  service.running:
    - name: etcd
    - enable: True
    - watch:
{%- if cluster_ep %}
      - file: configure_etcd_service
{%- endif %}
      - cmd: etcd_package_install
    - require:
      - file: etcd_data_path
      - cmd: etcd_systemd_reload

{% for timer in ('etcd-backup.timer', 'etcd-defrag.timer') %}
{{ timer }}_running:
  service.running:
    - name: {{ timer }}
    - enable: True
    - watch:
      - file: /etc/systemd/system/{{ timer }}
    - require:
      - cmd: etcd_systemd_reload
{% endfor %}
