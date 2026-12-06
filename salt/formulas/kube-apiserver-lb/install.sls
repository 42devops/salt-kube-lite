kube-apiserver-lb-pkgs:
  pkg.installed:
    - name: haproxy
    - refresh: False
    - skip_verify: True
