unmount-swaps:
  cmd.run:
    - name: /sbin/swapoff -a
    - onlyif: test -n "$(swapon --noheadings)"

remove-swap-from-fstab:
  file.line:
    - name: /etc/fstab
    - content:
    - match: '\sswap\s'
    - mode: delete
    - onlyif: test -f /etc/fstab
