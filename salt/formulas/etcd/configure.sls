# note: this will be used to run etcdctl client command
/etc/sysconfig/etcdctl:
  file.managed:
    - source: salt://etcd/files/etcdctl.conf.jinja
    - template: jinja
    - user: etcd
    - group: etcd
    - mode: '0644'
    - makedirs: True
    - require:
      - cmd: etcd_package_install
      - user: etcd
      - group: etcd

/etc/systemd/system/etcd-defrag.service:
  file.managed:
    - source: salt://etcd/files/etcd-defrag.service.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/sysconfig/etcdctl

/etc/systemd/system/etcd-defrag.timer:
  file.managed:
    - source: salt://etcd/files/etcd-defrag.timer.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/systemd/system/etcd-defrag.service

etcd_defrag_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: /etc/systemd/system/etcd-defrag.service
      - file: /etc/systemd/system/etcd-defrag.timer

etcd_defrag_timer_running:
  service.running:
    - name: etcd-defrag.timer
    - enable: True
    - watch:
      - file: /etc/systemd/system/etcd-defrag.timer
    - require:
      - cmd: etcd_defrag_systemd_reload
