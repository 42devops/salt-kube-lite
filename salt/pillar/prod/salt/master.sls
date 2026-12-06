salt:
  master:
    log_level: info
    open_mode: False
    auto_accept: False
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
    peer:
      .*:
        - x509.sign_remote_certificate
    peer_run:
      .*:
        - match.compound_matches
    file_roots:
      prod:
        - /srv/salt/prod
        - /srv/salt/prod/roles
        - /srv/formulas
    pillar_roots:
      prod:
        - /srv/pillar/prod
    verify_env: True
    features:
      x509_v2: True
