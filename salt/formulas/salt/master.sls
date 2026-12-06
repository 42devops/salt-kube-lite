{%- set salt_cfg = salt['pillar.get']('salt', {}) -%}
{%- set install_packages = salt_cfg.get('install_packages', False) -%}
{%- set remove_config = salt_cfg.get('master_remove_config', True) -%}

{%- if salt_cfg.get('pin_version', True) and grains['os_family'] == 'Debian' %}
include:
  - .pin
{%- endif %}

{%- if install_packages %}
salt-master-pkg:
  pkg.installed:
    - name: salt-master
    - require_in:
      - service: salt-master
    - watch_in:
      - service: salt-master
{%- endif %}

salt-master-config:
  file.managed:
    - name: /etc/salt/master.d/master.conf
    - source: salt://salt/files/master.conf.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0640'
    - makedirs: True

{%- if remove_config %}
remove-default-master-conf-file:
  file.absent:
    - name: /etc/salt/master
{%- endif %}

{%- for legacy in ('_defaults.conf', 'f_defaults.conf', 'engine.conf', 'lxc_profiles.conf', 'reactor.conf') %}
remove-legacy-master-{{ legacy }}:
  file.absent:
    - name: /etc/salt/master.d/{{ legacy }}
{%- endfor %}

salt-master-async-restart:
  cmd.run:
    - name: 'systemd-run --no-block --on-active=1s --timer-property=AccuracySec=100ms systemctl restart salt-master'
    - onchanges:
{%- if install_packages %}
      - pkg: salt-master-pkg
{%- endif %}
      - file: salt-master-config
{%- if remove_config %}
      - file: remove-default-master-conf-file
{%- endif %}
{%- for legacy in ('_defaults.conf', 'f_defaults.conf', 'engine.conf', 'lxc_profiles.conf', 'reactor.conf') %}
      - file: remove-legacy-master-{{ legacy }}
{%- endfor %}

salt-master:
  service.running:
    - name: salt-master
    - enable: True
    - order: last
