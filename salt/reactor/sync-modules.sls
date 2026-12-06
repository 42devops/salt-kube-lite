sync_modules:
  local.saltutil.sync_all:
    - tgt: {{ data['id'] }}
    - kwarg:
        saltenv: {{ opts.get('file_roots', {}).keys() | list | first if opts is defined and opts.get('file_roots') else 'local' }}
