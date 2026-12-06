{%- set arch = 'arm64' if grains['osarch'] in ['arm64', 'aarch64'] else 'amd64' -%}
{%- set package_url = salt.caasp_pillar.get('kubernetes:lookup:package_url', 'https://dl.k8s.io') -%}
{%- set version = salt.caasp_pillar.get('kubernetes:lookup:version') -%}
{%- set hash = salt.caasp_pillar.get('kubernetes:lookup:kubelet:hashes:' + arch, salt.caasp_pillar.get('kubernetes:lookup:kubelet:hash', '')) -%}
{%- set local_install = salt.caasp_pillar.get('kubernetes:lookup:local_install', True) -%}

kubelet-package-download:
  file.managed:
    - name: /usr/local/bin/kubelet
{%- if local_install %}
    - source: salt://kubelet/files/kubelet
{%- else %}
    - source: {{ package_url }}/{{ version }}/bin/linux/{{ arch }}/kubelet
{%- endif %}
{%- if hash %}
    - source_hash: sha256={{ hash }}
{%- endif %}
    - mode: '0755'

configure-kubelet-service:
  file.managed:
    - name: /etc/systemd/system/kubelet.service
    - source: salt://kubelet/files/service.kubelet.conf.jinja
    - template: jinja

kubelet_systemd_reload:
  cmd.run:
    - name: systemctl daemon-reload
    - onchanges:
      - file: configure-kubelet-service
