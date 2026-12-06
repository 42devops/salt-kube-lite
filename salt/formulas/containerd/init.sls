{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set local_install = salt['pillar.get']('kubernetes:lookup:local_install', True) -%}
{%- set containerd_version = salt['pillar.get']('containerd:version') -%}
{%- set containerd_hash = salt['pillar.get']('containerd:hashes:' + arch, salt['pillar.get']('containerd:hash', '')) -%}
{%- set crictl_version = salt['pillar.get']('critools:version') -%}
{%- set crictl_hash = salt['pillar.get']('critools:hashes:' + arch, salt['pillar.get']('critools:hash', '')) -%}
{%- set runc_version = salt['pillar.get']('runc:version', 'v1.4.4') -%}
{%- set runc_hash = salt['pillar.get']('runc:hashes:' + arch, salt['pillar.get']('runc:hash', '')) -%}
{%- set containerd_tarball = 'containerd-' + containerd_version + '-linux-' + arch + '.tar.gz' -%}
{%- set crictl_tarball = 'crictl-' + crictl_version + '-linux-' + arch + '.tar.gz' -%}

upload_containerd_package:
  file.managed:
    - name: /tmp/{{ containerd_tarball }}
    - source: {{ ('salt://containerd/files/' + containerd_tarball) if local_install else ('https://github.com/containerd/containerd/releases/download/v' + containerd_version + '/' + containerd_tarball) }}
{%- if containerd_hash %}
    - source_hash: sha256={{ containerd_hash }}
{%- endif %}

containerd_install:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        rm -rf /tmp/containerd-extract && mkdir -p /tmp/containerd-extract
        tar xzf /tmp/{{ containerd_tarball }} -C /tmp/containerd-extract
        install -m 0755 /tmp/containerd-extract/bin/* /usr/local/bin/
        rm -rf /tmp/containerd-extract
    - unless: test -x /usr/local/bin/containerd && /usr/local/bin/containerd --version | grep -q "{{ containerd_version }}"
    - require:
      - file: upload_containerd_package

upload_critools_package:
  file.managed:
    - name: /tmp/{{ crictl_tarball }}
    - source: {{ ('salt://containerd/files/' + crictl_tarball) if local_install else ('https://github.com/kubernetes-sigs/cri-tools/releases/download/' + crictl_version + '/' + crictl_tarball) }}
{%- if crictl_hash %}
    - source_hash: sha256={{ crictl_hash }}
{%- endif %}

critools_install:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        rm -rf /tmp/crictl-extract && mkdir -p /tmp/crictl-extract
        tar xzf /tmp/{{ crictl_tarball }} -C /tmp/crictl-extract
        install -m 0755 /tmp/crictl-extract/crictl /usr/local/bin/crictl
        rm -rf /tmp/crictl-extract
    - unless: test -x /usr/local/bin/crictl && /usr/local/bin/crictl --version | grep -q "{{ crictl_version | replace('v', '') }}"
    - require:
      - file: upload_critools_package

runc-package-install:
  file.managed:
    - name: /usr/local/bin/runc
    - source: {{ ('salt://containerd/files/runc.' + arch) if local_install else ('https://github.com/opencontainers/runc/releases/download/' + runc_version + '/runc.' + arch) }}
{%- if runc_hash %}
    - source_hash: sha256={{ runc_hash }}
{%- endif %}
    - mode: '0755'

containerd_kernel_modules_conf:
  file.managed:
    - name: /etc/modules-load.d/k8s.conf
    - mode: '0644'
    - makedirs: True
    - contents: |
        overlay
        br_netfilter

{% for mod in ('overlay', 'br_netfilter') %}
load_{{ mod }}_module:
  kmod.present:
    - name: {{ mod }}
{% endfor %}

k8s_bridge_sysctl_conf:
  file.managed:
    - name: /etc/sysctl.d/99-k8s-bridge.conf
    - mode: '0644'
    - makedirs: True
    - contents: |
        net.bridge.bridge-nf-call-iptables = 1
        net.bridge.bridge-nf-call-ip6tables = 1
        net.ipv4.ip_forward = 1
    - require:
      - kmod: load_br_netfilter_module

apply_k8s_sysctl:
  cmd.run:
    - name: sysctl -p /etc/sysctl.d/99-k8s-bridge.conf
    - onchanges:
      - file: k8s_bridge_sysctl_conf

configure-containerd:
  file.managed:
    - name: /etc/containerd/config.toml
    - source: salt://containerd/files/config.toml
    - mode: '0644'
    - makedirs: True

configure-crictl:
  file.managed:
    - name: /etc/crictl.yaml
    - mode: '0644'
    - contents: |
        runtime-endpoint: unix:///var/run/containerd/containerd.sock
        image-endpoint: unix:///var/run/containerd/containerd.sock
        timeout: 10
        debug: false

configure-systemd-containerd-service:
  file.managed:
    - name: /etc/systemd/system/containerd.service
    - mode: '0644'
    - contents: |
        [Unit]
        Description=containerd container runtime
        After=network.target
        [Service]
        ExecStartPre=-/sbin/modprobe overlay
        ExecStart=/usr/local/bin/containerd
        Restart=always
        RestartSec=5
        Delegate=yes
        KillMode=process
        OOMScoreAdjust=-999
        LimitNOFILE=1048576
        LimitNPROC=infinity
        LimitCORE=infinity
        [Install]
        WantedBy=multi-user.target

containerd_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-systemd-containerd-service

containerd_running:
  service.running:
    - name: containerd
    - enable: True
    - watch:
      - file: configure-containerd
      - file: configure-systemd-containerd-service
      - cmd: containerd_install
    - require:
      - cmd: containerd_systemd_reload
      - file: runc-package-install
      - kmod: load_overlay_module
      - kmod: load_br_netfilter_module
