# salt-kube-lite

[English](./README.md) | 简体中文

基于 [Kubernetes The Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way) 的 SaltStack 3008 自动化代码仓库，用于从零部署并长期维护 Kubernetes `v1.32.3` 集群。

## 组件版本

| 组件 | 版本 |
| --- | --- |
| 基础操作系统 | Ubuntu 24.04 LTS / Rocky Linux 9（`amd64` 与 `arm64`） |
| SaltStack | `3008` LTS（Onedir，Broadcom 官方源，`x509_v2`） |
| Kubernetes | `v1.32.3`（`dl.k8s.io`） |
| etcd | `v3.5.36` GA（`etcd-io/etcd`） |
| containerd | `v2.2.10` GA（v2 配置，启用 `SystemdCgroup = true`） |
| runc | `v1.4.4` GA |
| CNI 插件 | `v1.6.2`（`bridge`、`loopback` 与持久化静态路由） |
| crictl (`cri-tools`) | `v1.32.0` |
| CoreDNS | `v1.11.3`（`registry.k8s.io/coredns/coredns:v1.11.3`） |
| 本地四层代理 | HAProxy `2.8` LTS（`kube-apiserver-lb.service`） |

全部脚本、清单与 Pillar 同时支持 `amd64` 和 `arm64`。所有组件版本号与 SHA256 校验和统一维护在 [versions.yaml](./versions.yaml)。

## 目录结构

```text
salt-kube-lite/
├── Makefile                  # 统一入口（裸金属部署、本地 Lab、静态检查、打包）
├── versions.yaml             # 组件版本与 amd64/arm64 SHA256 单一事实来源
├── docs/                     # 裸金属部署与 Day-2 运维手册（中/英文）
├── inventory/                # 集群清单模板（3 节点融合与 6 节点高可用）
├── salt/                     # 全部 SaltStack 配置与代码
│   ├── states/               # top.sls、节点角色定义与 Day-0/Day-2 编排
│   ├── formulas/             # 组件 Formula（etcd、kube-*、containerd、salt、haproxy）
│   ├── pillar/               # 默认基线（local/）与生产覆盖（prod/）Pillar
│   ├── reactor/              # Salt Master 事件响应动作
│   ├── _grains/              # 自定义 Grain
│   ├── _macros/              # 可复用 Jinja 宏（证书签发、kubectl）
│   ├── _modules/             # 自定义执行模块（sklite、caasp_*）
│   └── _states/              # 自定义状态模块（caasp_cmd、caasp_retriable）
├── scripts/                  # 生产裸金属部署、构建与版本同步脚本
├── lab/                      # 自包含 Docker/Podman 本地实验环境（lab.sh、Containerfile.*）
└── tests/                    # 静态检查、302 模板渲染测试、管线与 E2E 测试
```

## 架构设计

### PKI 与安全边界

Salt Master 默认关闭 `open_mode` 和 `auto_accept`，运维人员需逐台验收节点公钥。Salt `x509_v2` 按角色划分三条签发策略（`kube_master`、`kube_node`、`kube_proxy`），业务叶证书有效期 365 天（默认 2048 位 RSA，可通过 Pillar 调整；根 CA 为 4096 位 RSA）。Salt Mine ACL 仅允许 `roles:kube-master` 节点拉取 `ca.key`、`sa.key` 与 `encryption.key`。CA 节点首次启动时自动生成集群唯一的 32 字节密钥，`kube-apiserver` 使用 `aesgcm`（`EncryptionConfiguration` `apiserver.config.k8s.io/v1`）加密存储于 etcd 中的 Secret，并支持多密钥在线轮换。控制面与 kubelet 全部 TLS 端点强制要求 TLS 1.2 及以上版本（`VersionTLS12`）。

### 控制面与高可用

`kube-apiserver` 移除了危险的 `api/all=true`，根据 `roles:kube-master` 节点数量自动设置 `--apiserver-count`，并配置并发请求限流（`--max-requests-inflight=400`、`--max-mutating-requests-inflight=200`）。`kube-controller-manager` 与 `kube-scheduler` 默认启用选主并仅监听 `127.0.0.1`。每个工作节点通过本机 HAProxy 四层代理（`kube-apiserver-lb`，监听 `127.0.0.1:16443`）转发流量至全部控制面节点，开启主动 TCP 健康检查（`inter 3s fall 2 rise 2`）并在后端失活时立即断开陈旧长连接（`on-marked-down shutdown-sessions`）；也可将 `lb.mode` 设为 `external` 对接外部 VIP。全链路 TLS 加密的 `etcd` 集群启用周期自动压缩、8 GiB 后端配额、本地 `2381` 指标端点、最佳努力 I/O 调度优先级以及每周错峰碎片整理（`etcd-defrag.timer`）。

### 工作节点、内核调优与网络

全部核心守护进程（`etcd`、`kube-apiserver`、`kube-controller-manager`、`kube-scheduler`、`containerd`、`kubelet`、`kube-proxy`）均配置 `OOMScoreAdjust=-999`、`Restart=always` 以及抬升后的文件描述符上限（数据面与存储组件为 `LimitNOFILE=1048576`），HAProxy 配置 `OOMScoreAdjust=-998`。Salt 自动下发生产级内核参数（`fs.file-max`、`fs.inotify.max_user_instances`、`fs.inotify.max_user_watches`、`vm.max_map_count`、`net.core.somaxconn`、`net.ipv4.tcp_max_syn_backlog`、`net.netfilter.nf_conntrack_max`），并在 `/proc/sys` 只读的容器环境中自动跳过不可写项。

每个 `kubelet` 启用 Webhook 鉴权、`podPidsLimit: 4096`、`kubeReserved`、`systemReserved`、软硬驱逐阈值以及优雅节点关机（`shutdownGracePeriod: 30s`、`shutdownGracePeriodCriticalPods: 10s`）。集群 Service 网段为 `10.96.0.0/16`（`10.96.0.1` 分配给 `kubernetes`，`10.96.0.10` 分配给 CoreDNS），`kube-proxy` 支持 `iptables` 与 `ipvs`（`strictARP: true`）。网络默认使用 CNI `bridge` 配合持久化跨节点 Pod CIDR 静态路由，并支持切换 `cni.plugin` 为 Cilium `1.16.5` 及可选 `kubeProxyReplacement`。CoreDNS `v1.11.3` 部署包含 `endpointslices` RBAC、主机名反亲和策略与 `PodDisruptionBudget`（`minAvailable: 1`）。

### Salt 运维治理与 Day-2 生命周期

Salt Master 限制任务缓存保留时间（`keep_jobs: 48`）、收敛 CLI 汇总等待时间（`gather_job_timeout: 15`）、默认使用 `worker_threads: 5`，并且仅在节点成员真实变化时（`salt/presence/change` 且 `new` 或 `lost` 非空）触发 `orch.update-etc-hosts`，避免大规模重启引发 Reactor 风暴。Minion 启用断连退避重连（`random_reauth_delay: 15`、`master_alive_interval: 30`）、带随机抖动的定时任务（Mine 与 Grains 刷新配置 `splay: 60`，每日执行一次 `sklite.certs`），并禁用开机隐式 `startup_states`。

Salt 根据 Grains、Pillar 与 Mine 自动渲染按角色定制的 `/etc/motd` 运维看板，并同步自定义执行模块 `sklite`：

- `sklite.health` 检查 systemd 服务、Swap、`br_netfilter`、根分区与 etcd 磁盘占用，并执行真实 L4/L7 探活（`etcd /health`、`kube-apiserver /livez`、`kube-controller-manager` 与 `kube-scheduler /healthz`、`kubelet /healthz`、`containerd.sock` 及本机 HAProxy `16443` 端口）。
- `sklite.certs` 审计 `/etc/pki/*.crt` 及集群根 CA 证书有效期并汇总 `min_days_left`。
- `sklite.drift` 比对节点实际运行二进制版本与 Pillar 目标版本，同时排查滞留的编排状态标志。
- `sklite.summary` 输出节点硬件、角色、操作系统与组件版本摘要。

控制面节点在 `/etc/kubernetes/monitoring/` 下自动生成 Prometheus 采集配置和 7 条核心告警规则。每日 `etcd-backup.timer` 落盘并校验快照（当配置了 `backup_s3_uri` 但缺少 `aws` CLI 时直接报错退出，拒绝静默跳过），`/usr/local/bin/etcd-restore-verify.sh` 负责无损恢复演练。所有 Day-2 编排在变更节点前均执行 etcd 仲裁健康门禁，覆盖逐节点带 Raft 校验的滚动升级（`orch.upgrade`）、证书轮换（`orch.rotate-certs`）、Secret 加密密钥在线无损轮换（`orch.rotate-encryption-key`）、工作节点扩容（`orch.add-node`）与安全下线（`orch.remove-node`）。生产覆盖配置见 [salt/pillar/prod/README.zh-CN.md](./salt/pillar/prod/README.zh-CN.md)。

## 快速开始

### 裸金属生产部署

完整部署步骤、防火墙端口矩阵、无外网离线安装与灾难恢复手册见 [docs/BAREMETAL_DEPLOYMENT.zh-CN.md](./docs/BAREMETAL_DEPLOYMENT.zh-CN.md)。

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# 按实际机房修改 inventory/cluster.yaml 中的 IP、SSH 配置、VIP 与角色后执行：
make deploy INVENTORY=inventory/cluster.yaml
```

### 本地实验环境（Docker 或 Podman）

本地实验环境使用与真实物理机完全一致的 `scripts/deploy-baremetal.sh` 驱动 systemd + SSH 容器节点。脚本自动识别 Docker 或 Podman，并行拉起节点，自动缓存 CoreDNS、`nginx:1.27-alpine` 与 `pause:3.10` 的 OCI 镜像至 `.cache/lab-images/`，默认将 `./dist` 只读挂载至主节点 `/srv`（`LAB_FAST_SYNC=1`，传入 `LAB_FAST_SYNC=0` 可测完整 SSH `rsync`），支持 `LAB_OS=ubuntu24`（默认）与 `LAB_OS=rocky9`。

```bash
# 拉起 3 台全新 systemd + SSH 节点并完成集群部署
make lab-up
make lab-deploy

# SSH 登录控制面（自动显示 /etc/motd）
make lab-ssh
# 登录工作节点：make lab-ssh NODE=lab-worker01

# 在宿主机巡检集群状态、健康探针、证书有效期与版本漂移
make lab-status
make lab-health
make lab-certs
make lab-drift

# 彻底清理本地实验环境
make lab-down
```

一键执行端到端自动化验证（完成后自动清理）：

```bash
# 3 节点全流程部署、mTLS kubeconfig、MOTD、sklite 巡检、etcd 备份与强制证书轮换
make lab-e2e
LAB_OS=rocky9 make lab-e2e

# 在线 aesgcm Secret 密钥轮换 + 第 4 节点在线扩缩容
make lab-scale

# 4 节点三主高可用集群 + 主控制面宕机与 Worker HAProxy 自动切流演练
make lab-ha-failover

# 强制指定 Docker 引擎
ENGINE=docker make lab-e2e
```

如需在本地验证独立 Linux 内核特性（例如 `ip_vs` 内核模块或真实 `chrony` 守护进程），可使用 [Lima](https://lima-vm.io/) 或 [Multipass](https://multipass.run/) 启动三台 Ubuntu 24.04 或 Rocky 9 虚拟机，将 IP 填入 `inventory/cluster.yaml` 后执行 `make deploy INVENTORY=inventory/cluster.yaml`。

### 组件版本与校验和升级

一键拉取官方 `amd64`/`arm64` SHA256 并原子同步至 `versions.yaml`、`Makefile`、`scripts/download.sh` 与 `salt/pillar/local/*`：

```bash
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

### 静态检查与深度安全验证

```bash
# 单进程执行 Python AST、YAML、versions.yaml、302 个模板渲染与裸金属清单测试
make lint

# 传统 3 节点 Podman/Docker P0-P3 深度断言套件
make download
make e2e
make e2e-down
```

### Day-2 常用运维命令

```bash
# 变更前执行 Dry-Run 预览差异
make deploy-plan INVENTORY=inventory/cluster.yaml

# 全集群功能探活、X.509 证书有效期审计与二进制版本漂移检测
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml
make deploy-drift INVENTORY=inventory/cluster.yaml

# 手动触发 etcd 快照并执行无损临时目录恢复演练
make deploy-backup INVENTORY=inventory/cluster.yaml

# 续签临期业务证书（经 deploy-baremetal.sh 传入 --force 可强制立即轮换）
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# Secret 加密密钥在线无损轮换
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml

# 滚动升级：仲裁健康门禁、etcd 备份、etcd 逐台升级与校验、控制面滚动升级、工作节点逐台排空升级、更新 CoreDNS
make deploy-upgrade INVENTORY=inventory/cluster.yaml

# 扩容新工作节点或安全排空下线节点
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

在裸金属或本地实验引导阶段，`scripts/deploy-baremetal.sh` 按静态 IP 自动识别每台节点的内网网卡并写入 `netiface` Grain（`salt/pillar/local/common/init.sls` 中的 `hw:netiface` 作为兜底）。修改系统包请编辑 `salt/pillar/local/common/packages_ubuntu.sls` 或 `salt/pillar/local/common/packages_centos.sls`，修改集群参数请编辑 `inventory/cluster.yaml` 后运行 `make render-inventory`。

## 参考项目

- https://github.com/kelseyhightower/kubernetes-the-hard-way
- https://github.com/BadgerOps/salt-workspace
- https://github.com/mitodl/salt-ops
- https://github.com/kubic-project/salt
