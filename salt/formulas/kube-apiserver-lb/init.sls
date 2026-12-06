{%- set lb_mode = salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- if lb_mode == 'local' %}
include:
  - .install
  - .configure
{% else %}
kube-apiserver-lb-disabled:
  service.dead:
    - name: kube-apiserver-lb
    - enable: False
{% endif %}
