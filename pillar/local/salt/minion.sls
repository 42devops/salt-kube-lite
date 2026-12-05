salt:
  minion:
    master: salt
    log_level: info
    multiprocessing: True
    saltenv: local
    mine_interval: 5
    pillarenv_from_saltenv: True
    features:
      x509_v2: True
