# Native Salt minion maintenance schedules (managed by formulas/salt/minion.sls).
# Jitter (splay) prevents fleet-wide synchronized spikes on the Salt Master.
# Orchestrated highstates remain explicit to avoid colliding with upgrades or cert rotation.
schedule:
  refresh_mine:
    function: mine.update
    minutes: 30
    splay: 60
    maxrunning: 1
    jid_include: true
  refresh_grains:
    function: saltutil.refresh_grains
    minutes: 60
    splay: 60
    maxrunning: 1
    jid_include: true
  audit_certs:
    function: sklite.certs
    hours: 24
    splay: 300
    maxrunning: 1
    jid_include: true
