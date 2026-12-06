containerd_kernel_modules_conf:
  file.managed:
    - name: /etc/modules-load.d/k8s.conf
    - contents: |
        overlay
        br_netfilter
    - mode: '0644'
    - makedirs: True

load_overlay_module:
  kmod.present:
    - name: overlay

load_br_netfilter_module:
  kmod.present:
    - name: br_netfilter

k8s_bridge_sysctl_conf:
  file.managed:
    - name: /etc/sysctl.d/kubernetes.conf
    - contents: |
        net.bridge.bridge-nf-call-iptables = 1
        net.bridge.bridge-nf-call-ip6tables = 1
        net.ipv4.ip_forward = 1
    - mode: '0644'
    - makedirs: True
    - require:
      - kmod: load_br_netfilter_module

apply_k8s_sysctl:
  cmd.run:
    - name: sysctl -p /etc/sysctl.d/kubernetes.conf
    - onchanges:
      - file: k8s_bridge_sysctl_conf
    - require:
      - kmod: load_br_netfilter_module

/etc/containerd/:
  file.directory:
    - mode: '0755'
    - makedirs: True

configure-containerd:
  file.managed:
    - name: /etc/containerd/config.toml
    - source: salt://containerd/files/config.toml
    - mode: '0644'
    - require:
      - file: /etc/containerd/

configure-crictl:
  file.managed:
    - name: /etc/crictl.yaml
    - contents: |
        runtime-endpoint: unix:///var/run/containerd/containerd.sock
        image-endpoint: unix:///var/run/containerd/containerd.sock
        timeout: 10
        debug: false
    - mode: '0644'

configure-systemd-containerd-service:
  file.managed:
    - name: /etc/systemd/system/containerd.service
    - source: salt://containerd/files/containerd.service
    - mode: '0644'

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
      - file: configure-containerd
      - file: configure-systemd-containerd-service
      - cmd: containerd_install
      - cmd: containerd_systemd_reload
      - file: runc-package-install
      - kmod: load_overlay_module
      - kmod: load_br_netfilter_module
