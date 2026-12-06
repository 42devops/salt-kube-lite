/etc/haproxy/kube-apiserver-lb.cfg:
  file.managed:
    - source: salt://kube-apiserver-lb/files/kube-apiserver-lb.conf.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - makedirs: True
    - require:
      - pkg: kube-apiserver-lb-pkgs

/etc/systemd/system/kube-apiserver-lb.service:
  file.managed:
    - source: salt://kube-apiserver-lb/files/kube-apiserver-lb.service.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/haproxy/kube-apiserver-lb.cfg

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
