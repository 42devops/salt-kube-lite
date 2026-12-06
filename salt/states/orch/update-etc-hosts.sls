{%- set env = saltenv | default(pillar.get('saltenv', 'local')) -%}
{%- set updates_all_target = 'G@roles:salt or G@roles:kube-master or G@roles:kube-minion or G@roles:etcd' %}

# Wait for minions to publish network.ip_addrs to Salt Mine before refreshing hosts and MOTD.
{%- if salt.saltutil.runner('mine.get', tgt=updates_all_target, fun='network.ip_addrs', tgt_type='compound') | length > 0 %}
update-etc-hosts-and-motd:
  salt.state:
    - tgt: '{{ updates_all_target }}'
    - tgt_type: compound
    - saltenv: {{ env }}
    - queue: True
    - sls:
      - etc-hosts
      - motd
{%- else %}
no-minions-in-mine:
  test.nop: []
{%- endif %}
