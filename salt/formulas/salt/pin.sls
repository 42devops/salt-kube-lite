{%- set salt_cfg = salt['pillar.get']('salt', {}) -%}
{%- set pin_version = salt_cfg.get('pin_version', True) -%}
{%- set pin_target = salt_cfg.get('version') or (salt_cfg.get('release', '3008') ~ '.*') -%}

{%- if pin_version and pin_target and grains['os_family'] == 'Debian' %}
salt-pin-version:
  file.managed:
    - name: /etc/apt/preferences.d/salt-pin-1001
    - mode: '0644'
    - contents: |
        # Managed by Salt. Do not edit by hand.
        Package: salt-*
        Pin: version {{ pin_target }}
        Pin-Priority: 1001
    - order: 2

salt-pin-legacy-absent:
  file.absent:
    - name: /etc/apt/preferences.d/salt
    - order: 2
{%- endif %}
