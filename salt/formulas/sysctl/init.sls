{%- set sysctl_cfg = salt['pillar.get']('sysctl', {}) -%}
{%- set config_dir = sysctl_cfg.get('lookup', {}).get('config', {}).get('location', '/etc/sysctl.d') -%}
{%- set params = sysctl_cfg.get('params', {}) -%}

{%- for param_name, param in params.items() %}
{%- set sysctl_path = '/proc/sys/' + param_name.replace('.', '/') %}
sysctl-present-{{ param_name }}:
  sysctl.present:
    - name: {{ param_name }}
{%- if param is mapping %}
    - value: {{ param['value'] }}
{%- if param.get('config') %}
    - config: {{ config_dir }}/{{ param['config'] }}
{%- endif %}
{%- else %}
    - value: {{ param }}
{%- endif %}
    - onlyif: test -w {{ sysctl_path }}
{%- endfor %}
