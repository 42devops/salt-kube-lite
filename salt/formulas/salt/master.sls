{%- set master_cfg = salt['pillar.get']('salt:master', {}) -%}

salt-master-config:
  file.managed:
    - name: /etc/salt/master.d/master.conf
    - user: root
    - group: root
    - mode: '0640'
    - makedirs: True
    - contents: |
        # Managed by Salt (formulas/salt/master.sls). Do not edit by hand.
{{ master_cfg | yaml(False) | indent(8, True) }}

remove-default-master-conf-file:
  file.absent:
    - name: /etc/salt/master

salt-master-async-restart:
  cmd.run:
    - name: 'systemd-run --no-block --on-active=1s --timer-property=AccuracySec=100ms systemctl restart salt-master'
    - onchanges:
      - file: salt-master-config
      - file: remove-default-master-conf-file

salt-master:
  service.running:
    - name: salt-master
    - enable: True
    - order: last
