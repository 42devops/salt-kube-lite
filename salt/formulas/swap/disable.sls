{%- set is_container = grains.get('virtual', '') in ['container', 'lxc', 'docker', 'podman'] or grains.get('virtual_subtype', '') in ['Docker', 'Podman', 'LXC'] or salt['file.file_exists']('/run/.containerenv') or salt['file.file_exists']('/.dockerenv') -%}

{% if not is_container %}
unmount-swaps:
  cmd.run:
    - name: /sbin/swapoff -a
    - onlyif: test -n "$(swapon --noheadings)"
{% endif %}

remove-swap-from-fstab:
  file.line:
    - name: /etc/fstab
    - content:
    - match: '\sswap\s'
    - mode: delete
    - onlyif: test -f /etc/fstab
