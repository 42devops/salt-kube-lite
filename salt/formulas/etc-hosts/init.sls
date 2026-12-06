{%- set has_mine = salt['mine.get']('*', 'network.ip_addrs') | length > 0 -%}
{% if 'no_hosts' not in salt['grains.get']('roles', []) and has_mine %}
/etc/hosts:
  file.blockreplace:
    - marker_start: "#-- start Salt managed hosts - DO NOT MODIFY --"
    - marker_end:   "#-- end Salt managed hosts --"
    - source:       salt://etc-hosts/hosts.jinja
    - template:     jinja
    - append_if_not_found: True
{% endif %}