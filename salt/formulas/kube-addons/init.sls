{% if 'kube-master' in salt['grains.get']('roles', []) %}
include:
  - kube-config
  - .coredns

/etc/kubernetes/addons:
  file.directory:
    - user:     root
    - group:    root
    - dir_mode: '0755'
    - makedirs: True

{% from '_macros/kubectl.jinja' import kubectl_apply_template with context %}

{{ kubectl_apply_template("salt://kube-addons/namespace.yaml.jinja",
                          "/etc/kubernetes/addons/namespace.yaml") }}

{{ kubectl_apply_template("salt://kube-addons/rbac_kubelet.yaml.jinja",
                          "/etc/kubernetes/addons/rbac_kubelet.yaml") }}
{% endif %}
