{%- set salt_cfg = salt['pillar.get']('salt', {}) -%}
{%- set install_packages = salt_cfg.get('install_packages', False) -%}
{%- set remove_config = salt_cfg.get('minion_remove_config', True) -%}
{%- set schedule_cfg = salt['pillar.get']('schedule', {}) -%}
{%- set beacons_cfg = salt['pillar.get']('beacons', {}) -%}

{%- if salt_cfg.get('pin_version', True) and grains['os_family'] == 'Debian' %}
include:
  - .pin
{%- endif %}

{%- if install_packages %}
salt-minion-pkg:
  pkg.installed:
    - name: salt-minion
    - require_in:
      - service: salt-minion
{%- endif %}

salt-minion-config:
  file.managed:
    - name: /etc/salt/minion.d/minion.conf
    - source: salt://salt/files/minion.conf.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0640'
    - makedirs: True

salt-minion-signing-policies:
  file.managed:
    - name: /etc/salt/minion.d/signing_policies.conf
    - source: salt://caserver/files/signing_policies.conf
    - user: root
    - group: root
    - mode: '0640'
    - makedirs: True

salt-minion-schedule:
{%- if schedule_cfg %}
  file.managed:
    - name: /etc/salt/minion.d/schedule.conf
    - user: root
    - group: root
    - mode: '0640'
    - contents: |
        # Managed by Salt (pillar/salt/schedule.sls).
{{ {'schedule': schedule_cfg} | yaml(False) | indent(8, True) }}
{%- else %}
  file.absent:
    - name: /etc/salt/minion.d/schedule.conf
{%- endif %}

salt-minion-beacons:
{%- if beacons_cfg %}
  file.managed:
    - name: /etc/salt/minion.d/beacons.conf
    - user: root
    - group: root
    - mode: '0640'
    - contents: |
        # Managed by Salt (pillar/salt/beacons.sls).
{{ {'beacons': beacons_cfg} | yaml(False) | indent(8, True) }}
{%- else %}
  file.absent:
    - name: /etc/salt/minion.d/beacons.conf
{%- endif %}

{%- if remove_config %}
remove-default-minion-conf-file:
  file.absent:
    - name: /etc/salt/minion
{%- endif %}

{%- for legacy in ('_defaults.conf', 'f_defaults.conf', 'engine.conf', 'reactor.conf') %}
remove-legacy-minion-{{ legacy }}:
  file.absent:
    - name: /etc/salt/minion.d/{{ legacy }}
{%- endfor %}

salt-minion-async-restart:
  cmd.run:
    - name: 'systemd-run --no-block --on-active=1s --timer-property=AccuracySec=100ms systemctl restart salt-minion'
    - onchanges:
{%- if install_packages %}
      - pkg: salt-minion-pkg
{%- endif %}
      - file: salt-minion-config
      - file: salt-minion-signing-policies
      - file: salt-minion-schedule
      - file: salt-minion-beacons
{%- if remove_config %}
      - file: remove-default-minion-conf-file
{%- endif %}

salt-minion:
  service.running:
    - name: salt-minion
    - enable: True
    - order: last
