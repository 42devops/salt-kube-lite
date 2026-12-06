include:
  - cert.require

{% from '_macros/certs.jinja' import certs with context %}
{% from '_macros/kubectl.jinja' import kube_binary with context %}

{{ certs('node:' + grains['nodename'],
         pillar['ssl']['kubelet_crt'],
         pillar['ssl']['kubelet_key'],
         cn = 'system:node:' + grains['nodename'],
         o = 'system:nodes') }}

{{ kube_binary('kubelet') }}

{% for d in (pillar['paths']['var_kubelet'], '/etc/kubernetes/manifests') %}
{{ d }}:
  file.directory:
    - user: root
    - group: root
    - dir_mode: '0755'
    - makedirs: True
{% endfor %}

kubeconfig:
  file.managed:
    - name: {{ pillar['paths']['kubelet_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - x509: {{ pillar['ssl']['kubelet_crt'] }}
    - defaults:
        user: 'system:node:{{ grains["nodename"] }}'
        client_certificate: {{ pillar['ssl']['kubelet_crt'] }}
        client_key: {{ pillar['ssl']['kubelet_key'] }}

kubelet-config:
  file.managed:
    - name: /var/lib/kubelet/kubelet-config.yaml
    - source: salt://kubelet/files/kubelet-config.yaml.jinja
    - template: jinja
    - makedirs: True
    - mode: '0644'

configure-kubelet-service:
  file.managed:
    - name: /etc/systemd/system/kubelet.service
    - contents: |
        [Unit]
        Description=Kubernetes Kubelet
        After=network-online.target containerd.service
        Wants=network-online.target
        Requires=containerd.service
        [Service]
        ExecStart=/usr/local/bin/kubelet --config=/var/lib/kubelet/kubelet-config.yaml --kubeconfig={{ pillar['paths']['kubelet_config'] }} --v={{ pillar['kube_log_level'] }}
        Restart=always
        RestartSec=5
        LimitNOFILE=1048576
        LimitNPROC=infinity
        TasksMax=infinity
        OOMScoreAdjust=-999
        [Install]
        WantedBy=multi-user.target

kubelet_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kubelet-service

kubelet_running:
  service.running:
    - name: kubelet
    - enable: True
    - watch:
      - file: kubelet-package-download
      - file: configure-kubelet-service
      - file: kubelet-config
      - file: kubeconfig
      - x509: {{ pillar['ssl']['kubelet_crt'] }}
    - require:
      - cmd: kubelet_systemd_reload

kubelet-health-check:
  cmd.run:
    - name: curl -fsS --max-time 5 http://127.0.0.1:10248/healthz
    - unless: curl -fsS --max-time 5 http://127.0.0.1:10248/healthz
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kubelet_running
