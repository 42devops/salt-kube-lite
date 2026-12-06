{%- set chrony_enabled = salt['pillar.get']('chrony:enabled', True) -%}
{%- set chrony_conf = '/etc/chrony/chrony.conf' if grains['os_family'] == 'Debian' else '/etc/chrony.conf' -%}
{%- set chrony_service = 'chrony' if grains['os_family'] == 'Debian' else 'chronyd' -%}
{%- set ntp_servers = salt['pillar.get']('chrony:ntpservers', salt['pillar.get']('chrony:servers', ['0.pool.ntp.org', '1.pool.ntp.org'])) -%}
{%- set is_container = grains.get('virtual', '') in ['container', 'lxc', 'docker', 'podman'] or grains.get('virtual_subtype', '') in ['Docker', 'Podman', 'LXC'] or salt['file.file_exists']('/run/.containerenv') or salt['file.file_exists']('/.dockerenv') -%}

{% if chrony_enabled %}
{% if not is_container %}
chrony-pkg:
  pkg.installed:
    - name: chrony
    - retry: {attempts: 3, interval: 5}
{% endif %}

chrony-config:
  file.managed:
    - name: {{ chrony_conf }}
    - mode: '0644'
    - makedirs: True
    - contents: |
{%- for srv in ntp_servers %}
        pool {{ srv }} iburst maxsources 4
{%- endfor %}
        driftfile /var/lib/chrony/chrony.drift
        makestep 1.0 3
        rtcsync
        logdir /var/log/chrony

{% if not is_container %}
chrony-service:
  service.running:
    - name: {{ chrony_service }}
    - enable: True
    - watch: [file: chrony-config]
    - require: [pkg: chrony-pkg]
{% endif %}
{% endif %}
