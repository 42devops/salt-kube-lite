{% from '_macros/kubectl.jinja' import kube_binary with context %}
{{ kube_binary('kubectl', '/usr/local/bin/kubectl') }}
