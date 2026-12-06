{%- if salt['pillar.get']('cni:plugin', 'bridge').lower() == 'bridge' -%}
{%- set netiface = grains.get('netiface', salt['pillar.get']('hw:netiface', 'eth1')) -%}
{%- set this_ip = grains['ip4_interfaces'][netiface][0] -%}
{%- set pod_cidrs = salt['pillar.get']('cni:pod_cidrs', {}) -%}
{%- set workers = salt['mine.get']('roles:kube-minion', 'network.ip_addrs', tgt_type='grain') -%}

/usr/local/bin/k8s-pod-routes.sh:
  file.managed:
    - mode: '0755'
    - contents: |
        #!/bin/bash
        set -e
{%- for w, addrs in workers.items() | sort if addrs and addrs[0] != this_ip %}
        ip route replace {{ pod_cidrs.get(w, '10.200.' + addrs[0].split('.')[-1] + '.0/24') }} via {{ addrs[0] }} dev {{ netiface }}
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
    - onchanges: [file: /etc/systemd/system/k8s-pod-routes.service]

k8s_pod_routes_apply:
  cmd.run:
    - name: /usr/local/bin/k8s-pod-routes.sh
    - unless: |
        {%- for w, addrs in workers.items() | sort if addrs and addrs[0] != this_ip %}
        ip route show {{ pod_cidrs.get(w, '10.200.' + addrs[0].split('.')[-1] + '.0/24') }} | grep -q 'via {{ addrs[0] }} ' &&
        {%- endfor %}
        true
    - require: [file: /usr/local/bin/k8s-pod-routes.sh]

k8s_pod_routes_enable:
  service.enabled:
    - name: k8s-pod-routes
    - require: [file: /etc/systemd/system/k8s-pod-routes.service, cmd: k8s_pod_routes_systemd_reload]
{%- endif -%}
