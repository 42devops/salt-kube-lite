include:
  - cert.require

{% if not salt['file.file_exists']('/etc/pki/ca.key') or not salt['file.file_exists']('/etc/pki/ca.crt') %}
/etc/pki/ca.key:
  x509.private_key_managed:
    - algo: rsa
    - keysize: 4096
    - backup: True
    - user: root
    - group: root
    - mode: '0400'
    - require:
      - file: /etc/pki

/etc/pki/ca.crt:
  x509.certificate_managed:
    - signing_private_key: /etc/pki/ca.key
    - CN: CA
    - C: US
    - ST: Washington
    - L: Seattle
    - O: Kubernetes
    - OU: Kubernetes The Hard Way
    - basicConstraints: "critical, CA:true"
    - keyUsage: "critical, cRLSign, keyCertSign"
    - subjectKeyIdentifier: hash
    - authorityKeyIdentifier: keyid:always
    - days_valid: 3653
    - days_remaining: 0
    - backup: True
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - x509: /etc/pki/ca.key
{% endif %}

{% for path, mode in (('/etc/pki/ca.key', '0400'), ('/etc/pki/ca.crt', '0644')) %}
ensure {{ path }}:
  file.managed:
    - name: {{ path }}
    - replace: False
    - user: root
    - group: root
    - mode: '{{ mode }}'
{% endfor %}

{% if not salt['file.file_exists']('/etc/pki/sa.key') or not salt['file.file_exists']('/etc/pki/sa.crt') %}
create_sakey:
  x509.private_key_managed:
    - name: /etc/pki/sa.key
    - algo: rsa
    - keysize: {{ pillar.get('certificate_information', {}).get('keysize', 2048) }}
    - backup: True
    - user: root
    - group: root
    - mode: '0400'
    - require:
      - file: /etc/pki
      - sls: cert.require

create_sacrt:
  x509.certificate_managed:
    - name: /etc/pki/sa.crt
    - signing_private_key: /etc/pki/ca.key
    - signing_cert: /etc/pki/ca.crt
    - private_key: /etc/pki/sa.key
    - CN: service-accounts
    - basicConstraints: "critical, CA:false"
    - keyUsage: "critical, digitalSignature, keyEncipherment"
    - extendedKeyUsage: "clientAuth"
    - days_valid: 3653
    - days_remaining: 0
    - backup: True
    - user: root
    - group: root
    - mode: '0644'
    - require:
      - x509: create_sakey
{% endif %}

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
