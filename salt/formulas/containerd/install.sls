{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}
{%- set containerd_version = salt.caasp_pillar.get('containerd:version') -%}
{%- set containerd_hash = salt.caasp_pillar.get('containerd:hashes:' + arch, salt.caasp_pillar.get('containerd:hash', '')) -%}
{%- set crictl_version = salt.caasp_pillar.get('critools:version') -%}
{%- set crictl_hash = salt.caasp_pillar.get('critools:hashes:' + arch, salt.caasp_pillar.get('critools:hash', '')) -%}
{%- set runc_version = salt.caasp_pillar.get('runc:version', 'v1.4.4') -%}
{%- set runc_hash = salt.caasp_pillar.get('runc:hashes:' + arch, salt.caasp_pillar.get('runc:hash', '')) -%}
{%- set containerd_tarball = 'containerd-' + containerd_version + '-linux-' + arch + '.tar.gz' -%}
{%- set crictl_tarball = 'crictl-' + crictl_version + '-linux-' + arch + '.tar.gz' -%}

upload_containerd_package:
  file.managed:
    - name: /tmp/{{ containerd_tarball }}
{%- if local_install %}
    - source: salt://containerd/files/{{ containerd_tarball }}
{%- else %}
    - source: https://github.com/containerd/containerd/releases/download/v{{ containerd_version }}/{{ containerd_tarball }}
{%- endif %}
{%- if containerd_hash %}
    - source_hash: sha256={{ containerd_hash }}
{%- endif %}

containerd_install:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        rm -rf /tmp/containerd-extract
        mkdir -p /tmp/containerd-extract
        tar xzf /tmp/{{ containerd_tarball }} -C /tmp/containerd-extract
        install -m 0755 /tmp/containerd-extract/bin/* /usr/local/bin/
        rm -rf /tmp/containerd-extract
    - unless: test -x /usr/local/bin/containerd && /usr/local/bin/containerd --version | grep -q "{{ containerd_version }}"
    - require:
      - file: upload_containerd_package

upload_critools_package:
  file.managed:
    - name: /tmp/{{ crictl_tarball }}
{%- if local_install %}
    - source: salt://containerd/files/{{ crictl_tarball }}
{%- else %}
    - source: https://github.com/kubernetes-sigs/cri-tools/releases/download/{{ crictl_version }}/{{ crictl_tarball }}
{%- endif %}
{%- if crictl_hash %}
    - source_hash: sha256={{ crictl_hash }}
{%- endif %}

critools_install:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        rm -rf /tmp/crictl-extract
        mkdir -p /tmp/crictl-extract
        tar xzf /tmp/{{ crictl_tarball }} -C /tmp/crictl-extract
        install -m 0755 /tmp/crictl-extract/crictl /usr/local/bin/crictl
        rm -rf /tmp/crictl-extract
    - unless: test -x /usr/local/bin/crictl && /usr/local/bin/crictl --version | grep -q "{{ crictl_version | replace('v', '') }}"
    - require:
      - file: upload_critools_package

runc-package-install:
  file.managed:
    - name: /usr/local/bin/runc
{%- if local_install %}
    - source: salt://containerd/files/runc.{{ arch }}
{%- else %}
    - source: https://github.com/opencontainers/runc/releases/download/{{ runc_version }}/runc.{{ arch }}
{%- endif %}
{%- if runc_hash %}
    - source_hash: sha256={{ runc_hash }}
{%- endif %}
    - mode: '0755'
