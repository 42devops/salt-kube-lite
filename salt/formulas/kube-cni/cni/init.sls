{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set local_install = salt['pillar.get']('kubernetes:lookup:local_install', True) -%}
{%- set ver = salt['pillar.get']('cni:cni_plugins_version', 'v1.6.2') -%}
{%- set hash = salt['pillar.get']('cni:cni_plugins_hashes:' + arch, salt['pillar.get']('cni:cni_plugins_hash', '')) -%}
{%- set tarball = 'cni-plugins-linux-' + arch + '-' + ver + '.tgz' -%}

{% for d in ('/opt/cni/bin', '/etc/cni/net.d') %}
{{ d }}:
  file.directory:
    - mode: '0755'
    - makedirs: True
{% endfor %}

upload_cni_plugins:
  file.managed:
    - name: /tmp/{{ tarball }}
    - source: {{ ('salt://kube-cni/cni/files/' + tarball) if local_install else ('https://github.com/containernetworking/plugins/releases/download/' + ver + '/' + tarball) }}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}

uarchive_cni_plugins:
  cmd.run:
    - shell: /bin/bash
    - name: 'set -euo pipefail; tar xzf /tmp/{{ tarball }} -C /opt/cni/bin && printf "%s\n" "{{ ver }}-{{ arch }}" > /opt/cni/bin/.cni-plugins-version.tmp && mv -f /opt/cni/bin/.cni-plugins-version.tmp /opt/cni/bin/.cni-plugins-version'
    - unless: test -x /opt/cni/bin/bridge && test -x /opt/cni/bin/loopback && grep -qx "{{ ver }}-{{ arch }}" /opt/cni/bin/.cni-plugins-version 2>/dev/null
    - require: [file: /opt/cni/bin, file: upload_cni_plugins]
