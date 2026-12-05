{%- set stream_pkg = 'libnginx-mod-stream' if grains['os_family'] == 'Debian' else 'nginx-mod-stream' -%}
kube-apiserver-lb-pkgs:
  pkg.installed:
    - pkgs:
      - nginx
      - {{ stream_pkg }}
    - refresh: False
    - skip_verify: True
