{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}
{%- set cni_plugins_version = salt.caasp_pillar.get('cni:cni_plugins_version', 'v1.6.2') -%}
{%- set cni_plugins_hash = salt.caasp_pillar.get('cni:cni_plugins_hashes:' + arch, salt.caasp_pillar.get('cni:cni_plugins_hash', '')) -%}
{%- set cni_tarball = 'cni-plugins-linux-' + arch + '-' + cni_plugins_version + '.tgz' -%}

/opt/cni/bin:
  file.directory:
    - mode: '0755'
    - makedirs: True

/etc/cni/net.d:
  file.directory:
    - mode: '0755'
    - makedirs: True

upload_cni_plugins:
  file.managed:
    - name: /tmp/{{ cni_tarball }}
{%- if local_install %}
    - source: salt://kube-cni/cni/files/{{ cni_tarball }}
{%- else %}
    - source: https://github.com/containernetworking/plugins/releases/download/{{ cni_plugins_version }}/{{ cni_tarball }}
{%- endif %}
{%- if cni_plugins_hash %}
    - source_hash: sha256={{ cni_plugins_hash }}
{%- endif %}

uarchive_cni_plugins:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        tar xzf /tmp/{{ cni_tarball }} -C /opt/cni/bin
        printf '%s\n' "{{ cni_plugins_version }}-{{ arch }}" > /opt/cni/bin/.cni-plugins-version.tmp
        mv -f /opt/cni/bin/.cni-plugins-version.tmp /opt/cni/bin/.cni-plugins-version
    - unless: test -x /opt/cni/bin/bridge && test -x /opt/cni/bin/loopback && grep -qx "{{ cni_plugins_version }}-{{ arch }}" /opt/cni/bin/.cni-plugins-version 2>/dev/null
    - require:
      - file: /opt/cni/bin
      - file: upload_cni_plugins
