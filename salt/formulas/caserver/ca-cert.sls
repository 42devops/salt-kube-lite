include:
  - cert.require

{{ pillar['ssl']['ca_dir'] }}:
  file.directory:
    - makedirs: True
    - user: root
    - group: root
    - mode: '0755'

{% set cacrt_dict = salt['mine.get']('roles:ca', 'ca.crt', tgt_type='grain') %}
{% set cacrt_list = cacrt_dict.values() | list %}
{% if cacrt_list and '/etc/pki/ca.crt' in cacrt_list[0] %}
{{ pillar['ssl']['ca_file'] }}:
  file.managed:
    - contents: |
{{ cacrt_list[0]['/etc/pki/ca.crt'] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: {{ pillar['ssl']['ca_dir'] }}

/var/lib/kubernetes/ca.crt:
  file.managed:
    - contents: |
{{ cacrt_list[0]['/etc/pki/ca.crt'] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '0644'
    - makedirs: True
{% endif %}

{% if 'kube-master' in salt['grains.get']('roles', []) %}
{% set cakey_dict = salt['mine.get']('roles:ca', 'ca.key', tgt_type='grain') %}
{% set cakey_list = cakey_dict.values() | list %}
{% if cakey_list and '/etc/pki/ca.key' in cakey_list[0] %}
ensure get {{ pillar['ssl']['ca_file_key'] }}:
  file.managed:
    - name: {{ pillar['ssl']['ca_file_key'] }}
    - contents: |
{{ cakey_list[0]['/etc/pki/ca.key'] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '0400'
    - makedirs: True
    - require:
      - file: {{ pillar['ssl']['ca_dir'] }}
{% endif %}
{% endif %}
