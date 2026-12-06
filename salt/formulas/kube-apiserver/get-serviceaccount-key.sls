{% set sakey_list = salt['mine.get']('roles:ca', 'sa.key', tgt_type='grain').values() | list %}
{% set sacrt_list = salt['mine.get']('roles:ca', 'sa.crt', tgt_type='grain').values() | list %}

{% if sakey_list and '/etc/pki/sa.key' in sakey_list[0] %}
{{ pillar['paths']['service_account_key'] }}:
  file.managed:
    - contents: |
{{ sakey_list[0]['/etc/pki/sa.key'] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '0400'
    - makedirs: True
{% elif opts is defined and opts.get('test') %}
{{ pillar['paths']['service_account_key'] }}:
  file.managed:
    - contents: '# Pending CA service-account key generation (dry-run)'
    - user: root
    - group: root
    - mode: '0400'
    - makedirs: True
{% endif %}

{% if sacrt_list and '/etc/pki/sa.crt' in sacrt_list[0] %}
{{ pillar['paths']['service_account_crt'] }}:
  file.managed:
    - contents: |
{{ sacrt_list[0]['/etc/pki/sa.crt'] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '0644'
    - makedirs: True
{% elif opts is defined and opts.get('test') %}
{{ pillar['paths']['service_account_crt'] }}:
  file.managed:
    - contents: '# Pending CA service-account cert generation (dry-run)'
    - user: root
    - group: root
    - mode: '0644'
    - makedirs: True
{% endif %}
