{%- set pkgs_cfg = salt['pillar.get']('packages:pkgs', {}) -%}
{%- set req_packages = pkgs_cfg.get('required', {}).get('pkgs', []) -%}
{%- set wanted_packages = pkgs_cfg.get('wanted', []) -%}
{%- set held_packages = pkgs_cfg.get('held', {}) -%}
{%- set unwanted_packages = pkgs_cfg.get('unwanted', []) -%}
{%- set all_deb_pkgs = (req_packages + wanted_packages) | unique | list -%}

{%- if grains['os_family'] == 'Debian' and all_deb_pkgs %}
pkg_apt_cache_refresh:
  cmd.run:
    - name: apt-get -o Acquire::http::Timeout=20 -o Acquire::https::Timeout=20 -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
    - retry:
        attempts: 3
        interval: 5
    - unless: dpkg -s {{ all_deb_pkgs | join(' ') }} >/dev/null 2>&1 || test -n "$(find /var/lib/apt/lists -maxdepth 1 -name '*Packages*' 2>/dev/null)"
{%- endif %}

{%- if req_packages %}
pkg_req_pkgs:
  pkg.installed:
    - pkgs: {{ req_packages | json }}
    - retry:
        attempts: 3
        interval: 5
{%- if grains['os_family'] == 'Debian' %}
    - require:
      - cmd: pkg_apt_cache_refresh
{%- endif %}
{%- endif %}

{%- if held_packages %}
held_pkgs:
  pkg.installed:
{%- if held_packages is mapping %}
    - pkgs:
{%- for p, v in held_packages.items() %}
      - {{ p }}: {{ v }}
{%- endfor %}
{%- else %}
    - pkgs: {{ held_packages | json }}
{%- endif %}
    - hold: true
    - update_holds: true
{%- if req_packages %}
    - require:
      - pkg: pkg_req_pkgs
{%- endif %}
{%- endif %}

{%- if wanted_packages %}
wanted_pkgs:
  pkg.installed:
    - pkgs: {{ wanted_packages | json }}
    - retry:
        attempts: 3
        interval: 5
{%- if req_packages %}
    - require:
      - pkg: pkg_req_pkgs
{%- endif %}
{%- endif %}

{%- if unwanted_packages %}
unwanted_pkgs:
  pkg.purged:
    - pkgs: {{ unwanted_packages | json }}
{%- endif %}
