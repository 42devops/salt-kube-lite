{%- for mine_fn, pki_path, dest, mode in (
  ('sa.key', '/etc/pki/sa.key', pillar['paths']['service_account_key'], '0400'),
  ('sa.crt', '/etc/pki/sa.crt', pillar['paths']['service_account_crt'], '0644'),
) -%}
{%- set vals = salt['mine.get']('roles:ca', mine_fn, tgt_type='grain').values() | list -%}
{%- if vals and pki_path in vals[0] %}
{{ dest }}:
  file.managed:
    - contents: |
{{ vals[0][pki_path] | indent(8, True) }}
    - user: root
    - group: root
    - mode: '{{ mode }}'
    - makedirs: True
{%- elif opts is defined and opts.get('test') %}
{{ dest }}:
  file.managed:
    - contents: '# Pending CA {{ mine_fn }} generation (dry-run)'
    - mode: '{{ mode }}'
    - makedirs: True
{%- endif %}
{%- endfor %}
