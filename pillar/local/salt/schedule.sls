# Native Salt minion maintenance schedules (managed by formulas/salt/minion.sls).
# Orchestrated highstates remain explicit to avoid colliding with upgrades or cert rotation.
schedule:
  refresh_mine:
    function: mine.update
    minutes: 30
    maxrunning: 1
    jid_include: true
  refresh_grains:
    function: saltutil.refresh_grains
    minutes: 60
    maxrunning: 1
    jid_include: true
