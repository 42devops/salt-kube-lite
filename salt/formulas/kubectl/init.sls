{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kubectl:hashes:' + arch, '') -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}

/usr/local/bin/kubectl:
  file.managed:
{%- if local_install %}
    - source: salt://kubectl/files/kubectl
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kubectl
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - user: root
    - group: root
    - mode: '0755'
