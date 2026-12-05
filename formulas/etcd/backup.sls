/usr/local/bin/etcd-backup.sh:
  file.managed:
    - source: salt://etcd/files/etcd-backup.sh.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0750'
    - require:
      - cmd: etcd_package_install

/usr/local/bin/etcd-restore-verify.sh:
  file.managed:
    - source: salt://etcd/files/etcd-restore-verify.sh.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0750'
    - require:
      - cmd: etcd_package_install

/etc/systemd/system/etcd-backup.service:
  file.managed:
    - source: salt://etcd/files/etcd-backup.service.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /usr/local/bin/etcd-backup.sh

/etc/systemd/system/etcd-backup.timer:
  file.managed:
    - source: salt://etcd/files/etcd-backup.timer.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/systemd/system/etcd-backup.service

etcd_backup_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: /etc/systemd/system/etcd-backup.service
      - file: /etc/systemd/system/etcd-backup.timer

etcd_backup_timer_running:
  service.running:
    - name: etcd-backup.timer
    - enable: True
    - watch:
      - file: /etc/systemd/system/etcd-backup.timer
    - require:
      - cmd: etcd_backup_systemd_reload
