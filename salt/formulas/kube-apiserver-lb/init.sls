{%- set lb_mode = salt['pillar.get']('kubernetes:lookup:kube-apiserver:lb:mode', 'local') -%}
{%- if lb_mode == 'local' %}
kube-apiserver-lb-pkgs:
  pkg.installed:
    - name: haproxy
    - refresh: False
    - skip_verify: True

/etc/haproxy/kube-apiserver-lb.cfg:
  file.managed:
    - source: salt://kube-apiserver-lb/files/kube-apiserver-lb.conf.jinja
    - template: jinja
    - mode: '0644'
    - makedirs: True
    - require:
      - pkg: kube-apiserver-lb-pkgs

/etc/systemd/system/kube-apiserver-lb.service:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Kubernetes API Server Local L4 TCP Load Balancer (HAProxy)
        After=network-online.target
        Wants=network-online.target
        [Service]
        Type=notify
        ExecStartPre=/usr/sbin/haproxy -c -f /etc/haproxy/kube-apiserver-lb.cfg
        ExecStart=/usr/sbin/haproxy -Ws -f /etc/haproxy/kube-apiserver-lb.cfg -p /run/kube-apiserver-lb.pid
        ExecReload=/usr/sbin/haproxy -c -f /etc/haproxy/kube-apiserver-lb.cfg
        ExecReload=/bin/kill -USR2 $MAINPID
        Restart=always
        RestartSec=3
        LimitNOFILE=65536
        OOMScoreAdjust=-998
        [Install]
        WantedBy=multi-user.target

kube_apiserver_lb_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: /etc/systemd/system/kube-apiserver-lb.service

kube_apiserver_lb_running:
  service.running:
    - name: kube-apiserver-lb
    - enable: True
    - watch:
      - file: /etc/haproxy/kube-apiserver-lb.cfg
      - file: /etc/systemd/system/kube-apiserver-lb.service
    - require:
      - pkg: kube-apiserver-lb-pkgs
      - cmd: kube_apiserver_lb_systemd_reload
{% else %}
kube-apiserver-lb-disabled:
  service.dead:
    - name: kube-apiserver-lb
    - enable: False
{% endif %}
