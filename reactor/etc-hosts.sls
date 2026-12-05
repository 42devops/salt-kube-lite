# Refresh cluster /etc/hosts and /etc/motd when minion presence changes.
update_etc_hosts:
  runner.state.orchestrate:
    - mods: orch.update-etc-hosts
    - saltenv: {{ opts.get('file_roots', {}).keys() | list | first if opts is defined and opts.get('file_roots') else 'local' }}
