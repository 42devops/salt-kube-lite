include:
  - cert.require

{% from '_macros/certs.jinja' import certs with context %}
{% from '_macros/kubectl.jinja' import kube_binary with context %}

{{ certs('kube-scheduler',
         pillar['ssl']['kube_scheduler_crt'],
         pillar['ssl']['kube_scheduler_key'],
         cn = 'system:kube-scheduler',
         o = 'system:kube-scheduler',
         signing_policy = 'kube_master') }}

{{ kube_binary('kube-scheduler') }}

kube-scheduler-config:
  file.managed:
    - name: {{ pillar['paths']['kube_scheduler_config'] }}
    - source: salt://kube-config/files/kubeconfig.jinja
    - makedirs: True
    - mode: '0600'
    - template: jinja
    - require:
      - x509: {{ pillar['ssl']['kube_scheduler_crt'] }}
    - defaults:
        user: 'system:kube-scheduler'
        client_certificate: {{ pillar['ssl']['kube_scheduler_crt'] }}
        client_key: {{ pillar['ssl']['kube_scheduler_key'] }}

configure-kube-scheduler-yaml:
  file.managed:
    - name: /etc/kubernetes/config/kube-scheduler.yaml
    - makedirs: True
    - mode: '0644'
    - contents: |
        apiVersion: kubescheduler.config.k8s.io/v1
        kind: KubeSchedulerConfiguration
        clientConnection: {kubeconfig: "{{ pillar['paths']['kube_scheduler_config'] }}"}
        leaderElection: {leaderElect: true}

configure-kube-scheduler-service:
  file.managed:
    - name: /etc/systemd/system/kube-scheduler.service
    - source: salt://kube-scheduler/files/service.kube-scheduler.conf.jinja
    - template: jinja

kube_scheduler_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kube-scheduler-service

kube-scheduler_running:
  service.running:
    - name: kube-scheduler
    - enable: True
    - watch:
      - file: kube-scheduler-package-download
      - file: configure-kube-scheduler-yaml
      - file: configure-kube-scheduler-service
      - file: kube-scheduler-config
      - x509: {{ pillar['ssl']['kube_scheduler_crt'] }}
    - require:
      - cmd: kube_scheduler_systemd_reload

kube-scheduler-health-check:
  cmd.run:
    - name: curl -fsSk --max-time 5 https://127.0.0.1:10259/healthz
    - unless: curl -fsSk --max-time 5 https://127.0.0.1:10259/healthz
    - retry:
        attempts: 15
        interval: 1
    - require:
      - service: kube-scheduler_running
