/etc/kubernetes/monitoring:
  file.directory:
    - user: root
    - group: root
    - mode: '0755'
    - makedirs: True

/etc/kubernetes/monitoring/prometheus-scrape.yaml:
  file.managed:
    - source: salt://kube-monitoring/files/prometheus-scrape.yaml.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/kubernetes/monitoring

/etc/kubernetes/monitoring/k8s-alerts.yaml:
  file.managed:
    - source: salt://kube-monitoring/files/k8s-alerts.yaml.jinja
    - template: jinja
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - file: /etc/kubernetes/monitoring
