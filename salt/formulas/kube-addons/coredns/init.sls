include:
  - kube-config

{% if 'kube-master' in salt['grains.get']('roles', []) and salt['pillar.get']('addons:dns', True) %}
{% from '_macros/kubectl.jinja' import kubectl_apply_dir_template with context %}
{{ kubectl_apply_dir_template("salt://kube-addons/coredns/manifests/",
                              "/etc/kubernetes/addons/dns/") }}
{% endif %}
