include:
  - cert.require

{{ pillar['ssl']['ca_dir'] }}:
  file.directory:
    - makedirs: True
    - mode: '0755'

{%- set cacrt = salt['mine.get']('roles:ca', 'ca.crt', tgt_type='grain').values() | list -%}
{%- if cacrt and '/etc/pki/ca.crt' in cacrt[0] %}
{% for dest in (pillar['ssl']['ca_file'], '/var/lib/kubernetes/ca.crt') %}
{{ dest }}:
  file.managed:
    - contents: |
{{ cacrt[0]['/etc/pki/ca.crt'] | indent(8, True) }}
    - mode: '0644'
    - makedirs: True
    - require: [file: {{ pillar['ssl']['ca_dir'] }}]
{% endfor %}
{%- endif %}

{%- if 'kube-master' in salt['grains.get']('roles', []) -%}
{%- set cakey = salt['mine.get']('roles:ca', 'ca.key', tgt_type='grain').values() | list -%}
{%- if cakey and '/etc/pki/ca.key' in cakey[0] %}
ensure get {{ pillar['ssl']['ca_file_key'] }}:
  file.managed:
    - name: {{ pillar['ssl']['ca_file_key'] }}
    - contents: |
{{ cakey[0]['/etc/pki/ca.key'] | indent(8, True) }}
    - mode: '0400'
    - makedirs: True
    - require: [file: {{ pillar['ssl']['ca_dir'] }}]
{%- endif %}
{%- endif %}
