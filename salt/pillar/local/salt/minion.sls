salt:
  minion:
    master: salt
    log_level: info
    multiprocessing: True
    saltenv: local
    mine_interval: 5
    pillarenv_from_saltenv: True
    startup_states: ''
    master_alive_interval: 30
    random_reauth_delay: 15
    recon_default: 1000
    recon_max: 10000
    recon_randomize: True
    features:
      x509_v2: True
