include:
  - cert.require
  - .install

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('node:' + grains['nodename'],
         pillar['ssl']['kubelet_crt'],
         pillar['ssl']['kubelet_key'],
         cn = 'system:node:' + grains['nodename'],
         o = 'system:nodes') }}

kubelet_var_dir:
  file.directory:
    - name: {{ pillar['paths']['var_kubelet'] }}
    - user: root
    - group: root
    - dir_mode: '0755'
    - makedirs: True

kubeconfig:
  file.managed:
    - name: {{ pillar['paths']['kubelet_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - template: jinja
    - makedirs: True
    - mode: '0600'
    - require:
      - caasp_retriable: {{ pillar['ssl']['kubelet_crt'] }}
      - file: kubelet_var_dir
    - defaults:
        user: 'system:node:{{ grains["nodename"] }}'
        client_certificate: {{ pillar['ssl']['kubelet_crt'] }}
        client_key: {{ pillar['ssl']['kubelet_key'] }}

ensure_pod_manifests_directory:
  file.directory:
    - name: /etc/kubernetes/manifests
    - user: root
    - group: root
    - dir_mode: '0755'
    - makedirs: True

kubelet-config:
  file.managed:
    - name: /var/lib/kubelet/kubelet-config.yaml
    - source: salt://kubelet/files/kubelet-config.yaml.jinja
    - template: jinja
    - makedirs: True
    - mode: '0644'
    - require:
      - file: kubelet_var_dir

kubelet_running:
  service.running:
    - name: kubelet
    - enable: True
    - watch:
      - file: kubelet-package-download
      - file: configure-kubelet-service
      - file: kubelet-config
      - file: kubeconfig
      - caasp_retriable: {{ pillar['ssl']['kubelet_crt'] }}
    - require:
      - file: kubelet-package-download
      - file: configure-kubelet-service
      - file: kubelet-config
      - file: kubeconfig
      - cmd: kubelet_systemd_reload
      - caasp_retriable: {{ pillar['ssl']['kubelet_crt'] }}

# Wait for the kubelet healthz endpoint.
kubelet-health-check:
  caasp_cmd.run:
    - name: curl -fsS --max-time 5 http://127.0.0.1:10248/healthz
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kubelet_running
