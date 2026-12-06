include:
  - cert.require
  - .install

{% from '_macros/certs.jinja' import certs with context %}
{{ certs('kube-scheduler',
         pillar['ssl']['kube_scheduler_crt'],
         pillar['ssl']['kube_scheduler_key'],
         cn = 'system:kube-scheduler',
         o = 'system:kube-scheduler',
         signing_policy = 'kube_master') }}

kube-scheduler-config:
  file.managed:
    - name: {{ pillar['paths']['kube_scheduler_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - makedirs: True
    - mode: '0600'
    - template: jinja
    - require:
      - caasp_retriable: {{ pillar['ssl']['kube_scheduler_crt'] }}
    - defaults:
        user: 'system:kube-scheduler'
        client_certificate: {{ pillar['ssl']['kube_scheduler_crt'] }}
        client_key: {{ pillar['ssl']['kube_scheduler_key'] }}

# Wait for kube-scheduler HTTPS health endpoint (port 10259).
kube-scheduler-health-check:
  caasp_cmd.run:
    - name: curl -fsSk --max-time 5 https://127.0.0.1:10259/healthz
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kube-scheduler_running
