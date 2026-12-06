mine_functions:
  ca.crt:
    - mine_function: x509.get_pem_entries
    - glob_path: /etc/pki/ca.crt
  sa.crt:
    - mine_function: x509.get_pem_entries
    - glob_path: /etc/pki/sa.crt
  sa.key:
    - mine_function: x509.get_pem_entries
    - glob_path: /etc/pki/sa.key
    - allow_tgt: 'roles:kube-master'
    - allow_tgt_type: 'grain'
  ca.key:
    - mine_function: x509.get_pem_entries
    - glob_path: /etc/pki/ca.key
    - allow_tgt: 'roles:kube-master'
    - allow_tgt_type: 'grain'
  encryption.key:
    - mine_function: cmd.shell
    - cmd: 'test -r /etc/pki/encryption-key && cat /etc/pki/encryption-key || true'
    - allow_tgt: 'roles:kube-master'
    - allow_tgt_type: 'grain'