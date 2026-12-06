{%- set minion_cfg = salt['pillar.get']('salt:minion', {}) -%}
{%- set schedule_cfg = salt['pillar.get']('schedule', {}) -%}
{%- set salt_ver = salt['pillar.get']('salt:version', '3008') -%}

{%- if grains['os_family'] == 'Debian' %}
salt-pin-version:
  file.managed:
    - name: /etc/apt/preferences.d/salt-pin-1001
    - mode: '0644'
    - makedirs: True
    - contents: |
        Package: salt-*
        Pin: version {{ salt_ver }}.*
        Pin-Priority: 1001
{%- endif %}

salt-minion-config:
  file.managed:
    - name: /etc/salt/minion.d/minion.conf
    - user: root
    - group: root
    - mode: '0640'
    - makedirs: True
    - contents: |
        # Managed by Salt (formulas/salt/minion.sls). Do not edit by hand.
{{ minion_cfg | yaml(False) | indent(8, True) }}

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

remove-default-minion-conf-file:
  file.absent:
    - name: /etc/salt/minion

salt-minion-async-restart:
  cmd.run:
    - name: 'systemd-run --no-block --on-active=1s --timer-property=AccuracySec=100ms systemctl restart salt-minion'
    - onchanges:
      - file: salt-minion-config
      - file: salt-minion-signing-policies
      - file: salt-minion-schedule
      - file: remove-default-minion-conf-file

salt-minion:
  service.running:
    - name: salt-minion
    - enable: True
    - order: last
