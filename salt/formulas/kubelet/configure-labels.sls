include:
  - kube-config

{% from '_macros/kubectl.jinja' import kubectl with context %}

{% if "kube-master" in salt['grains.get']('roles', []) %}
{{ kubectl("set-control-plane-label",
           "label node --overwrite " + grains['nodename'] + " node-role.kubernetes.io/control-plane=",
           onlyif="/bin/true") }}
{% else %}
{{ kubectl("clear-control-plane-label",
           "label node --overwrite " + grains['nodename'] + " node-role.kubernetes.io/control-plane-",
           onlyif="/bin/true",
           check_cmd="/bin/true") }}
{{ kubectl("add-worker-label",
           "label node --overwrite " + grains['nodename'] + " node-role.kubernetes.io/worker=",
           onlyif="/bin/true",
           check_cmd="/bin/true") }}
{% endif %}
