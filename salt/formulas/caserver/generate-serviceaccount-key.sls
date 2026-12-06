include:
  - cert.require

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
      - file: /etc/pki
      - x509: create_sakey
{% endif %}
