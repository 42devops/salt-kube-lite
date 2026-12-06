{%- set plugin = salt['pillar.get']('cni:plugin', 'bridge').lower() -%}
{%- if plugin == 'bridge' -%}
{%- set netiface = grains.get('netiface', salt.caasp_pillar.get('hw:netiface', 'eth1')) -%}
{%- set this_ip = grains['ip4_interfaces'][netiface][0] -%}
{%- set pod_cidrs = salt['pillar.get']('cni:pod_cidrs', {}) -%}
{%- set workers = salt['mine.get']('roles:kube-minion', 'network.ip_addrs', tgt_type='grain') -%}

/usr/local/bin/k8s-pod-routes.sh:
  file.managed:
    - mode: '0755'
    - contents: |
        #!/bin/bash
        set -e
{%- for worker_name, addrs in workers.items() | sort %}
  {%- if addrs %}
    {%- set worker_ip = addrs[0] %}
    {%- if worker_ip != this_ip %}
      {%- set default_subnet = '10.200.' + worker_ip.split('.')[-1] + '.0/24' %}
      {%- set worker_subnet = pod_cidrs.get(worker_name, default_subnet) %}
        ip route replace {{ worker_subnet }} via {{ worker_ip }} dev {{ netiface }}
    {%- endif %}
  {%- endif %}
{%- endfor %}

/etc/systemd/system/k8s-pod-routes.service:
  file.managed:
    - mode: '0644'
    - contents: |
        [Unit]
        Description=Kubernetes Pod Network Static Routes
        After=network-online.target
        Wants=network-online.target

        [Service]
        Type=oneshot
        RemainAfterExit=yes
        ExecStart=/usr/local/bin/k8s-pod-routes.sh

        [Install]
        WantedBy=multi-user.target

k8s_pod_routes_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: /etc/systemd/system/k8s-pod-routes.service

k8s_pod_routes_apply:
  cmd.run:
    - name: /usr/local/bin/k8s-pod-routes.sh
    - require:
      - file: /usr/local/bin/k8s-pod-routes.sh

k8s_pod_routes_enable:
  service.enabled:
    - name: k8s-pod-routes
    - require:
      - file: /etc/systemd/system/k8s-pod-routes.service
      - cmd: k8s_pod_routes_systemd_reload
{%- endif -%}
