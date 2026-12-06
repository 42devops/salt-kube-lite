{% if salt.caasp_pillar.get('cni:plugin') == 'flannel' %}
{% set etcd_networks_keys = salt.caasp_pillar.get('kubernetes:lookup:kube-controller-manager:cluster_cidr') %}
{% set key_domain = pillar['internal_infra_domain'] %}
{% if 'etcd' in salt['grains.get']('roles', []) %}
{% set cluster_ep = [] -%}
{% for server, addr in salt['mine.get']('roles:etcd', 'network.ip_addrs', tgt_type='grain').items() -%}
{% if addr and cluster_ep.append("https://" + addr[0] + ":2379") -%}
{% endif -%}
{% endfor -%}

setting_etcdkeys:
  cmd.run:
    - name: |
          ETCDCTL_API=3 /usr/local/bin/etcdctl \
          --cacert {{ pillar['ssl']['ca_file'] }} \
          --cert {{ pillar['ssl']['crt_file'] }} \
          --key {{ pillar['ssl']['key_file'] }} \
          --endpoints {{ cluster_ep|join(',') }} \
          put /{{ key_domain }}/network/config \
          '{"Network": "{{ etcd_networks_keys }}"}'
    - unless: |
          ETCDCTL_API=3 /usr/local/bin/etcdctl \
          --cacert {{ pillar['ssl']['ca_file'] }} \
          --cert {{ pillar['ssl']['crt_file'] }} \
          --key {{ pillar['ssl']['key_file'] }} \
          --endpoints {{ cluster_ep|join(',') }} \
          get /{{ key_domain }}/network/config | grep -q "{{ etcd_networks_keys }}"
{% endif %}
{% endif %}
