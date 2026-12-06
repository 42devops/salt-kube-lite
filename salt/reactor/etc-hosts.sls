# Refresh cluster /etc/hosts and /etc/motd only when minion membership actually changes.
{%- if data is defined and (data.get('new') or data.get('lost')) %}
update_etc_hosts:
  runner.state.orchestrate:
    - mods: orch.update-etc-hosts
    - saltenv: {{ opts.get('file_roots', {}).keys() | list | first if opts is defined and opts.get('file_roots') else 'local' }}
{%- endif %}
