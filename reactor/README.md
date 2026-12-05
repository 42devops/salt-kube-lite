# Salt reactors

The [Salt reactor system](https://docs.saltproject.io/en/latest/topics/reactor/) runs the SLS files in this directory when matching events arrive on the Salt Master event bus.

See `reactor:` in [pillar/local/salt/master.sls](../pillar/local/salt/master.sls) for the event tags bound to these actions (`etc-hosts.sls`, `sync-modules.sls`, and `update-mine.sls`).

## Debugging

Watch live Salt Master events with:

```bash
salt-run state.event pretty=true
```
