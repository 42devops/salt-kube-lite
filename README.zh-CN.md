# salt-kube-lite

[English](./README.md) | 简体中文

基于 SaltStack 3008 的 Kubernetes `v1.32.3` 裸机集群自动化部署与运维工具，参考 [Kubernetes The Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way) 实现。

## 组件版本

| 组件 | 版本 |
| --- | --- |
| 操作系统 | Ubuntu 24.04 LTS / Rocky Linux 9（`amd64`、`arm64`） |
| SaltStack | `3008` LTS（Onedir、Broadcom 源、`x509_v2`） |
| Kubernetes | `v1.32.3`（`dl.k8s.io`） |
| etcd | `v3.5.36` GA |
| containerd / runc / crictl | `v2.2.10` / `v1.4.4` / `v1.32.0` |
| CNI 插件 / CoreDNS | `v1.6.2` / `v1.11.3` |
| 本地 API 代理 | HAProxy `2.8` LTS（`kube-apiserver-lb.service`） |

所有组件版本与 `amd64`/`arm64` SHA256 校验和统一维护在 [versions.yaml](./versions.yaml)，由 `Makefile` 和 `scripts/download.sh` 直接读取。

## 目录结构

```text
salt-kube-lite/
├── Makefile                  # 统一 CLI 入口（deploy、lab、lint、package）
├── versions.yaml             # 版本与 SHA256 校验和单一事实来源
├── docs/                     # 裸机部署与 Day-2 运维指南（中/英）
├── inventory/                # 集群清单模板（3 节点融合与 6 节点高可用）
├── salt/                     # Salt 状态、Formula、Pillar、Reactor、宏与 sklite 模块
│   ├── states/               # Top 文件、角色定义与 Day-0/Day-2 编排
│   ├── formulas/             # 单文件组件 Formula（etcd、kube-*、containerd、haproxy、salt）
│   ├── pillar/               # 默认配置（local/）与生产覆盖（prod/）
│   ├── reactor/              # Salt Master 事件 Reactor
│   ├── _macros/              # 公共 Jinja 宏（certs、kubectl、kube_binary、etcd_health_gate）
│   └── _modules/             # 自定义 Salt 执行模块（sklite）
├── scripts/                  # 裸机 SSH 部署 CLI、下载器、清单渲染器、离线打包脚本
├── lab/                      # Docker/Podman systemd + SSH 本地实验环境（lab.sh、Containerfile.*）
└── tests/                    # 静态 lint、自动发现模板渲染测试与流水线回归测试
```

## 核心设计

- **PKI 与安全**：禁用 `open_mode` 和 `auto_accept`，通过 Salt `x509_v2` 角色签名策略（`kube_master`、`kube_node`、`kube_proxy`）签发 365 天 2048 位 RSA 叶子证书与 4096 位根 CA，Mine ACL 限制私钥仅对控制面可见；etcd 启用 `aesgcm` Secret 静态加密并支持零停机在线轮换；所有控制面与 kubelet 端口强制 TLS 1.2+。
- **控制面与高可用**：`kube-apiserver` 自动计算 `--apiserver-count` 并限制并发请求（`400`/`200`）；`kube-controller-manager` 与 `kube-scheduler` 绑定 `127.0.0.1` 并启用选主；工作节点通过本地 HAProxy（`127.0.0.1:16443`）执行主动 TCP 健康检查与故障会话秒断（`on-marked-down shutdown-sessions`），或切换 `lb_mode: external` 对接外部 VIP；etcd 启用 8 GiB 配额、自动压缩、本地监控端口（`2381`）、每日快照备份与恢复演练及每周错峰碎片整理。
- **工作节点与网络**：关键守护进程配置 `OOMScoreAdjust=-999` 与 `LimitNOFILE=1048576`；`kubelet` 启用 Webhook 鉴权、`podPidsLimit: 4096`、资源预留、软硬驱逐与优雅关机；网络支持 CNI `bridge`（带持久化 Pod 路由）或 Cilium `1.16.5`（可选 `kubeProxyReplacement`），支持 `iptables`/`ipvs`（`strictARP: true`），CoreDNS `v1.11.3` 带 `PodDisruptionBudget` 与反亲和。
- **Salt SRE 与持续期望状态收敛**：Master 限制任务缓存（`keep_jobs: 48`）、收敛超时（`gather_job_timeout: 15`）、5 工作线程，且仅在节点真实上下线时触发 `orch.update-etc-hosts`；Minion 同步 `sklite`（`health`、`certs`、`drift`、`enforce`、`summary`）、渲染实时 `/etc/motd`，并启用带安全护栏的三层持续收敛：每小时自动自愈无破坏底座配置（`sysctl`、`etc-hosts`、`chrony`、`motd`、`swap.disable`，存在 `*_in_progress` 编排锁时自动跳过）、每 4 小时全量只读配置漂移审计（`state.highstate test=True`），以及 Master 侧串行全量收敛（`orch.enforce`，带 etcd 健康门禁与 `batch: 1`）。生产覆盖由 `inventory/cluster.yaml` 渲染至 `salt/pillar/<env>/`。

## 快速开始

### 裸机生产部署

完整前置条件、防火墙端口矩阵、离线部署与灾备步骤见 [docs/BAREMETAL_DEPLOYMENT.zh-CN.md](./docs/BAREMETAL_DEPLOYMENT.zh-CN.md)。

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
make deploy INVENTORY=inventory/cluster.yaml
```

### 本地实验环境（Docker 或 Podman）

```bash
# 交互式 3 节点环境（LAB_OS=ubuntu24|rocky9，ENGINE=auto|docker|podman）
make lab-up && make lab-deploy
make lab-ssh                     # 或：make lab-ssh NODE=lab-worker01
make lab-health && make lab-certs && make lab-drift
make lab-down

# 全自动端到端验证（结束后自动清理）
make lab-e2e                     # 3 节点部署、冒烟测试、sklite、etcd 备份与强制证书轮换
LAB_OS=rocky9 make lab-e2e       # Rocky Linux 9 完整验证
make lab-scale                   # aesgcm 密钥在线轮换 + 第 4 节点在线扩容与安全下线
make lab-ha-failover             # 4 节点 3 Master 高可用部署 + 主 apiserver 故障切换演练
```

### 静态检查与版本升级

```bash
make lint
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

### Day-2 常用运维命令

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml
make deploy-drift INVENTORY=inventory/cluster.yaml
make deploy-enforce INVENTORY=inventory/cluster.yaml
make deploy-backup INVENTORY=inventory/cluster.yaml
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

## 参考资料

- https://github.com/kelseyhightower/kubernetes-the-hard-way
- https://github.com/BadgerOps/salt-workspace
- https://github.com/mitodl/salt-ops
- https://github.com/kubic-project/salt
