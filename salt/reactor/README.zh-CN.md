# Salt Reactor 事件响应

[English](./README.md) | 简体中文

[Salt Reactor 系统](https://docs.saltproject.io/en/latest/topics/reactor/)在 Salt Master 事件总线收到匹配事件时触发本目录下的 SLS 动作。

事件绑定定义在 [salt/pillar/local/salt/master.sls](../pillar/local/salt/master.sls) 的 `reactor:` 字段中：

- `salt/presence/change` 触发 `etc-hosts.sls`，仅当 `data.new` 或 `data.lost` 非空时才执行 `orch.update-etc-hosts`。不在 `salt/minion/*/start` 上绑定该动作，避免节点批量重启时引发 Reactor 风暴。
- `salt/minion/*/start` 对新启动的 Minion 执行 `sync-modules.sls`（显式指定当前 `saltenv`）与 `update-mine.sls`。

## 调试

实时观察 Salt Master 事件总线：

```bash
salt-run state.event pretty=true
```
