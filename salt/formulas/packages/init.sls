{%- set pkgs_cfg = salt['pillar.get']('packages:pkgs', {}) -%}
{%- set req = pkgs_cfg.get('required', {}).get('pkgs', []) -%}
{%- set wanted = pkgs_cfg.get('wanted', []) -%}
{%- set all_pkgs = (req + wanted) | unique | list -%}
{%- set unwanted = pkgs_cfg.get('unwanted', []) -%}

{%- if grains['os_family'] == 'Debian' and all_pkgs %}
pkg_apt_cache_refresh:
  cmd.run:
    - name: apt-get -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
    - retry: {attempts: 3, interval: 5}
    - unless: dpkg -s {{ all_pkgs | join(' ') }} >/dev/null 2>&1 || test -n "$(find /var/lib/apt/lists -maxdepth 1 -name '*Packages*' 2>/dev/null)"
{%- endif %}

{%- if all_pkgs %}
pkg_req_pkgs:
  pkg.installed:
    - pkgs: {{ all_pkgs | json }}
    - retry: {attempts: 3, interval: 5}
{%- if grains['os_family'] == 'Debian' %}
    - require: [cmd: pkg_apt_cache_refresh]
{%- endif %}
{%- endif %}

{%- if unwanted %}
unwanted_pkgs:
  pkg.purged:
    - pkgs: {{ unwanted | json }}
{%- endif %}
