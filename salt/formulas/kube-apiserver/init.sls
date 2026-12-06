include:
  - caserver.ca-cert
  - cert
  - .get-serviceaccount-key
  - .install
  - kube-config

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('kube-apiserver',
         pillar['ssl']['kube_apiserver_crt'],
         pillar['ssl']['kube_apiserver_key'],
         cn = 'kubernetes',
         o = 'Kubernetes',
         signing_policy = 'kube_master') }}

{% set netiface = grains.get('netiface', salt.caasp_pillar.get('hw:netiface', 'eth1')) %}
{%- set this_ip = grains['ip4_interfaces'][netiface][0] %}
{%- set api_port = salt.caasp_pillar.get('kubernetes:lookup:kube-apiserver:apiserver_port', '6443') %}

kube-apiserver-wait-port-6443:
  caasp_cmd.run:
    - name: >-
        curl -fsS --max-time 5
        --cacert {{ pillar['ssl']['ca_file'] }}
        --cert {{ pillar['ssl']['kube_apiserver_crt'] }}
        --key {{ pillar['ssl']['kube_apiserver_key'] }}
        https://{{ this_ip }}:{{ api_port }}/livez
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kube_apiserver_running
