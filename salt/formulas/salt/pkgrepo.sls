{%- set salt_cfg = salt['pillar.get']('salt', {}) -%}
{%- set key_url = salt_cfg.get('key_url', 'https://packages.broadcom.com/artifactory/api/security/keypair/SaltProjectKey/public') -%}

{%- if grains['os_family'] == 'Debian' %}
{%- set keyring_path = '/etc/apt/keyrings/salt-archive-keyring.gpg' -%}
{%- set repo_uri = salt_cfg.get('pkgrepo_uri', 'https://packages.broadcom.com/artifactory/saltproject-deb') -%}

salt-apt-keyrings-dir:
  file.directory:
    - name: /etc/apt/keyrings
    - user: root
    - group: root
    - mode: '0755'
    - makedirs: True
    - order: 1

salt-pkgrepo-install-gpg-key:
  cmd.run:
    - shell: /bin/bash
    - name: |
        set -euo pipefail
        curl -fsSL "{{ key_url }}" | gpg --dearmor --yes -o "{{ keyring_path }}.tmp"
        mv -f "{{ keyring_path }}.tmp" "{{ keyring_path }}"
    - creates: {{ keyring_path }}
    - require:
      - file: salt-apt-keyrings-dir
    - order: 1

salt-pkgrepo-remove-legacy-list:
  file.absent:
    - name: /etc/apt/sources.list.d/saltstack.list
    - order: 1

salt-pkgrepo-install-saltstack-debian:
  file.managed:
    - name: /etc/apt/sources.list.d/salt.sources
    - user: root
    - group: root
    - mode: '0644'
    - contents: |
        X-Repolib-Name: Salt Project
        Description: Salt Project APT Repository
        Enabled: yes
        Types: deb
        URIs: {{ repo_uri }}
        Suites: stable
        Components: main
        Signed-By: {{ keyring_path }}
    - require:
      - cmd: salt-pkgrepo-install-gpg-key
    - order: 1

salt-pkgrepo-apt-update:
  cmd.run:
    - name: apt-get update
    - onchanges:
      - file: salt-pkgrepo-install-saltstack-debian
      - cmd: salt-pkgrepo-install-gpg-key
    - order: 1

{%- elif grains['os_family'] == 'RedHat' %}
{%- set repo_url = salt_cfg.get('pkgrepo_rpm', 'https://packages.broadcom.com/artifactory/saltproject-rpm/') -%}

salt-pkgrepo-install-saltstack-redhat:
  pkgrepo.managed:
    - name: salt-repo
    - humanname: Salt Project RPM Repository
    - baseurl: {{ repo_url }}
    - enabled: 1
    - gpgcheck: 1
    - gpgkey: {{ key_url }}
    - order: 1
{%- endif %}
