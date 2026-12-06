# Salt reactors

English | [简体中文](./README.zh-CN.md)

The [Salt reactor system](https://docs.saltproject.io/en/latest/topics/reactor/) runs the SLS files in this directory when matching events arrive on the Salt Master event bus.

Event bindings live under `reactor:` in [salt/pillar/local/salt/master.sls](../pillar/local/salt/master.sls):

- `salt/presence/change` runs `etc-hosts.sls`, which triggers `orch.update-etc-hosts` only when `data.new` or `data.lost` is non-empty. Keeping it off `salt/minion/*/start` prevents reactor storms during fleet restarts.
- `salt/minion/*/start` runs `sync-modules.sls` (explicitly targeting the active `saltenv`) and `update-mine.sls` for the starting minion.

## Debugging

Watch live Salt Master events with:

```bash
salt-run state.event pretty=true
```
