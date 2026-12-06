{% from '_macros/kubectl.jinja' import etcd_health_gate with context %}
{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set dry_run = pillar.get('test', False) -%}

{{ etcd_health_gate('pre-enforce-etcd-health', env) }}

{%- set tiers = [
  ('enforce-ca', 'roles:ca', 'pre-enforce-etcd-health'),
  ('enforce-etcd', 'roles:etcd', 'enforce-ca'),
  ('enforce-masters', 'roles:kube-master', 'enforce-etcd'),
  ('enforce-workers', 'roles:kube-minion', 'enforce-masters'),
] -%}
{%- for sid, tgt, req in tiers %}
{{ sid }}:
  salt.state:
    - tgt: {{ tgt | yaml_dquote }}
    - tgt_type: grain
    - saltenv: {{ env }}
    - highstate: True
    - test: {{ dry_run }}
    - batch: 1
    - queue: True
    - timeout: 300
    - require: [salt: {{ req }}]
{%- endfor %}
