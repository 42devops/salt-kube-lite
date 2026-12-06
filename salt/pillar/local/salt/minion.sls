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
    features: {x509_v2: True}

schedule:
  mine_update: {function: mine.update, minutes: 30, splay: 60, maxrunning: 1, return_job: False}
  grains_refresh: {function: saltutil.refresh_grains, minutes: 60, splay: 60, maxrunning: 1, return_job: False}
  cert_expiry_audit: {function: sklite.certs, hours: 24, splay: 300, maxrunning: 1, return_job: True}
  safe_config_enforce: {function: sklite.enforce, kwargs: {mode: safe}, minutes: 60, splay: 120, maxrunning: 1, return_job: True}
  config_drift_audit: {function: sklite.enforce, kwargs: {mode: full, test: True}, hours: 4, splay: 300, maxrunning: 1, return_job: True}
