include:
  - kube-cni.cni
  - .routes

/etc/cni/net.d/10-bridge.conf:
  file.managed:
    - source: salt://kube-cni/bridge/files/10-bridge.conf.jinja
    - template: jinja
    - mode: '0644'
    - require:
      - file: /etc/cni/net.d

/etc/cni/net.d/99-loopback.conf:
  file.managed:
    - mode: '0644'
    - contents: |
        {
          "cniVersion": "0.3.1",
          "type": "loopback"
        }
    - require:
      - file: /etc/cni/net.d
