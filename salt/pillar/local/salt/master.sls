salt:
  master:
    log_level: info
    open_mode: False
    state_output: mixed
    presence_events: True
    worker_threads: 5
    zmq_backlog: 2000
    timeout: 300
    gather_job_timeout: 15
    keep_jobs: 48
    max_event_size: 10485760
    minion_data_cache: True
    file_ignore_glob:
      - '*.pyc'
      - '*.swp'
      - '.git'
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
        - /srv/reactor/sync-modules.sls
        - /srv/reactor/update-mine.sls