salt:
  master:
    log_level: info
    open_mode: False
    state_output: mixed
    presence_events: True
    worker_threads: 5
    zmq_backlog: 2000
    timeout: 300
    auto_accept: False
    peer:
      .*:
        - x509.sign_remote_certificate
    peer_run:
      .*:
        - match.compound_matches
    file_roots:
      local:
        - /srv/salt/local
        - /srv/salt/local/roles
        - /srv/formulas
    pillar_roots:
      local:
        - /srv/pillar/local
    verify_env: True
    features:
      x509_v2: True
    reactor:
      - 'salt/presence/change':
        - /srv/reactor/etc-hosts.sls
      - 'salt/minion/*/start':
        - /srv/reactor/etc-hosts.sls
        - /srv/reactor/sync-modules.sls
        - /srv/reactor/update-mine.sls