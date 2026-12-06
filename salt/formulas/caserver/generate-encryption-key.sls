include:
  - cert.require

{% if not salt['file.file_exists']('/etc/pki/encryption-key') %}
create_encryption_key:
  cmd.run:
    - name: umask 077 && head -c 32 /dev/urandom | base64 -w 0 > /etc/pki/encryption-key
    - creates: /etc/pki/encryption-key
    - require:
      - file: /etc/pki
{% endif %}

ensure /etc/pki/encryption-key:
  file.managed:
    - name: /etc/pki/encryption-key
    - replace: False
    - user: root
    - group: root
    - mode: '0400'
    - require:
      - file: /etc/pki
