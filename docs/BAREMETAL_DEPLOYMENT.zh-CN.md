# 裸金属服务器从零部署手册

[English](./BAREMETAL_DEPLOYMENT.md) | 简体中文

本手册说明如何从全新裸金属 Linux 服务器（仅具备 SSH 与 `sudo` 权限）自动部署、验收并长期运维 Kubernetes `v1.32.3` 集群。

## 架构与推荐拓扑

同一份清单文件驱动以下两种拓扑。

1. 3 节点融合集群（参考 [inventory/cluster.example.yaml](../inventory/cluster.example.yaml)）
   - `salt` 节点承载 `salt`、`ca`、`kube-master` 与 `etcd`。
   - `worker01` 与 `worker02` 承载 `kube-minion` 与 `etcd`。
   - 默认启用 `lb_mode: local`，每个工作节点通过本机 HAProxy（`kube-apiserver-lb`，监听 `127.0.0.1:16443`）配合主动 TCP 健康检查转发控制面流量，无需额外硬件负载均衡器。

2. 6 节点生产高可用集群（参考 [inventory/cluster-ha.example.yaml](../inventory/cluster-ha.example.yaml)）
   - `salt-ca` 独立承载 `salt` 与 `ca` 角色，与业务工作负载物理隔离。
   - `master01`、`master02` 与 `master03` 承载 `kube-master` 与 3 节点 `etcd` 仲裁集群（建议挂载独立低延迟 SSD/NVMe 磁盘到 `/var/lib/etcd`）。
   - `worker01`、`worker02` 及更多节点承载 `kube-minion`。
   - 可选 `lb_mode: local`（节点本地 HAProxy）或 `lb_mode: external`（前端对接 Keepalived、HAProxy、F5 或云四层 LB 的 `api_vip`）。

## 前置条件

### 操作机或跳板机

- 已安装 `bash`、`ssh`、`rsync`、`curl`、`make` 以及 `python3`（含 `pyyaml` 或 `uv`）。
- 可通过 SSH 密钥免密登录全部目标服务器，且登录账号为 `root` 或具备无密码 `sudo` 权限。

### 目标裸金属服务器

- 操作系统支持 Ubuntu 24.04 LTS（推荐）、Ubuntu 22.04 LTS 或 Rocky Linux / AlmaLinux / RHEL 9（`amd64` 或 `arm64`）。
- 单节点最低配置为 2 核 CPU、2 GiB 内存与 20 GiB 可用根分区空间。生产环境建议控制面配置 4 核 8 GiB 以上、工作节点配置 8 核 16 GiB 以上，并为 `/var/lib/etcd` 挂载独立低延迟 SSD。
- 操作机与各节点时钟偏差需小于 30 秒，且每台节点内网网卡已配置位于 `network.mine_subnet_cidr` 内的静态 IPv4 地址。

### 防火墙端口矩阵

| 端口与协议 | 来源 | 目标 | 用途 |
| --- | --- | --- | --- |
| `22/TCP` | 操作机 | 全部节点 | SSH 引导、分发与运维 |
| `4505-4506/TCP` | 全部节点 | `roles:salt` | Salt Master 事件总线与文件服务 |
| `6443/TCP` | 全部节点、操作机、LB | `roles:kube-master` | `kube-apiserver` HTTPS API |
| `2379-2380/TCP` | `roles:etcd`、`roles:kube-master` | `roles:etcd` | etcd 客户端与 Raft 节点间通信 |
| `10250/TCP` | `roles:kube-master` | `roles:kube-minion` | Kubelet API（`exec`、`logs` 与探针） |
| `30000-32767/TCP,UDP` | 外部或内网客户端 | `roles:kube-minion` | Kubernetes NodePort 服务 |
| `8472/UDP`（仅 Cilium VXLAN） | `roles:kube-minion` | `roles:kube-minion` | Cilium 跨节点隧道封装 |
| `127.0.0.1:16443/TCP` | 本机 | 本机 worker | HAProxy `kube-apiserver-lb` 本地四层代理 |
| `127.0.0.1:2381/TCP` | 本机 | 本机 etcd | etcd 健康检查与 Prometheus 指标端点 |

`kube-controller-manager`（`10257`）与 `kube-scheduler`（`10259`）默认仅绑定 `127.0.0.1`，不对外暴露。

## 从零部署步骤

### 第 1 步：编写集群清单

从示例模板复制清单文件。`inventory/cluster.yaml` 已写入 `.gitignore`，防止私密内网 IP 被误提交到 Git。

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# 6 节点生产 HA 可改用：
# cp inventory/cluster-ha.example.yaml inventory/cluster.yaml
```

按实际机房修改 `inventory/cluster.yaml` 中的核心字段：

- `env`：环境名（如 `prod`），决定生成 `salt/pillar/<env>/` 与 `saltenv=<env>`。
- `arch`：目标服务器架构（`amd64` 或 `arm64`）。
- `ssh`：登录用户、端口、私钥路径，以及使用 `sudo` 时的 `become: true`。
- `network`：`mine_subnet_cidr`、`api_vip`、`api_fqdn`、`lb_mode`（`local` 或 `external`）、`cni_plugin`（`bridge` 或 `cilium`）与 `kube_proxy_mode`（`ipvs` 或 `iptables`）。
- `nodes`：节点主机名、内网 IP、SSH 地址与角色列表。`netiface` 留空时在预检与引导阶段按 IP 自动反查网卡；`pod_cidr` 留空时由生成器自动从 `cluster_cidr` 切分不重叠的 `/24` 子网。

### 第 2 步：执行一键全自动部署

```bash
make deploy INVENTORY=inventory/cluster.yaml
```

该命令按顺序执行以下 8 个阶段，任意阶段失败立即中止并返回非零退出码：

1. `preflight`：通过复用 SSH 连接（`ControlMaster`）并行检查全部节点的 OS、CPU、内存、磁盘、时钟偏差、目标 IP 网卡以及 `overlay`、`br_netfilter`、`ip_vs` 内核模块。
2. `render`：校验清单并生成 `salt/pillar/<env>/*`，并行下载并校验全部 GA 组件二进制的 SHA256，运行 `make lint`，最后构建 `./dist`。
3. `bootstrap`：并行设置主机名、关闭 swap、写入 Salt Master 初始 `/etc/hosts`、安装固定版本 Salt `3008` LTS、写入 `/etc/salt/grains`、`/etc/salt/master.d/master.conf`（`open_mode: False`、`auto_accept: False`、`timeout: 300`）与 `/etc/salt/minion.d/minion.conf`，并启动 Salt 服务。
4. `sync`：通过 `rsync -a --inplace --delete` 将 `./dist/` 增量同步到 Salt Master 的 `/srv/`。
5. `accept-keys`：打印清单内节点的公钥指纹，逐台执行 `salt-key -y -a`，收敛 `salt.master` 与 `salt.minion`（配置实际变化时才异步重启），同步自定义模块并刷新 Salt Mine。
6. `orchestrate`：在 Salt Master 执行 `salt-run state.orchestrate orch.kubernetes saltenv=<env>`。编排依次完成基础包、生产级 sysctl 参数、`chrony`、根 CA 与 365 天按角色隔离的 TLS 证书、32 字节 `aesgcm` Secret 加密密钥、8 GiB 配额 etcd 集群、串行（`batch: 1`）加固控制面、HAProxy 本地四层代理、工作节点、CNI 网络、带 `PodDisruptionBudget` 与反亲和策略的 CoreDNS 以及各节点 `/etc/motd`。
7. `verify`：在主控制面运行 `scripts/smoke-test.sh`（节点就绪、`aesgcm` 加密落盘、CoreDNS、`nginx:1.27-alpine` Deployment、`kubectl exec` 与 `logs`、NodePort HTTP 200），并校验控制面监听、etcd 定时任务与无损快照恢复演练。
8. `fetch-kubeconfig`：通过 `kubectl config view --raw --flatten` 导出内嵌证书的便携式 `admin.kubeconfig` 到 `~/.kube/salt-kube-lite-<env>.config`（权限 `0600`），并将 API 地址替换为 `https://<api_vip>:<apiserver_port>`。

### 第 3 步：验证操作机访问

```bash
export KUBECONFIG=~/.kube/salt-kube-lite-prod.config
kubectl get nodes -o wide
kubectl get pods -A
```

## 分阶段执行与变更审批

生产环境首次部署或变更前，可按单阶段执行并在编排前运行 Dry-Run 审查差异：

```bash
make preflight INVENTORY=inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml bootstrap
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml sync
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml accept-keys

# 变更前执行 Dry-Run 审查差异
make deploy-plan INVENTORY=inventory/cluster.yaml

# 确认无误后执行正式编排、验证并导出 kubeconfig
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml orchestrate
make deploy-verify INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml fetch-kubeconfig
```

## 离线与无外网机房部署

1. 在可联网机器上构建包含 `SHA256SUMS` 的离线制品包：

```bash
make offline-bundle ARCH=amd64 env=prod
# 输出：salt-kube-lite-offline-prod-amd64.tar.gz
```

2. 将本仓库与 `salt-kube-lite-offline-prod-amd64.tar.gz` 拷贝至内网跳板机，在 `inventory/cluster.yaml` 中将 `private_registry` 指向内网镜像仓库（需预先同步 `coredns:v1.11.3` 与业务基础镜像）。
3. 将目标服务器配置为内网 APT/RPM 镜像源（包含 Ubuntu/Rocky 基础包、`haproxy` 与 Salt `3008` LTS 包），然后执行：

```bash
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml deploy \
  --offline-bundle salt-kube-lite-offline-prod-amd64.tar.gz
```

## Day-2 生产运维

全部 Day-2 命令直接复用同一份 `inventory/cluster.yaml`。

### 健康巡检、证书审计与版本漂移检测

每台节点的 `/etc/motd` 会自动展示当前环境、角色、硬件、Kubernetes 版本、集群拓扑与对应角色常用命令。可在操作机直接调用 Salt 模块 `sklite` 执行全集群巡检：

```bash
# 检查全集群 systemd 服务、Swap、br_netfilter、磁盘占用以及真实 L4/L7 探针
make deploy-health INVENTORY=inventory/cluster.yaml

# 审计 /etc/pki/*.crt 与集群根 CA 有效期（默认 90 天告警阈值）
make deploy-certs INVENTORY=inventory/cluster.yaml

# 比对各节点运行二进制版本与 Pillar 目标版本，排查滞留编排标志
make deploy-drift INVENTORY=inventory/cluster.yaml
```

### 生产变更前本地预演

可在本地使用 Docker 或 Podman 启动 systemd + SSH 容器节点，运行与物理机完全一致的 `deploy-baremetal.sh` 流程：

```bash
# Ubuntu 24.04 或 Rocky Linux 9 三节点全流程自动预演并清理
make lab-e2e
LAB_OS=rocky9 make lab-e2e

# 在线 Secret 密钥轮换 + 第 4 节点在线扩缩容
make lab-scale

# 4 节点三主高可用集群 + 主 apiserver 停服与 Worker HAProxy 故障切换演练
make lab-ha-failover

# 分步交互调试
make lab-up && make lab-deploy
make lab-ssh
make lab-down
```

如需测试需要独立内核的特性（例如 `ip_vs` 或真实 `chrony` 守护进程），可使用 Lima 或 Multipass 创建三台 Ubuntu 24.04 或 Rocky 9 虚拟机，填入 `inventory/cluster.yaml` 后执行 `make deploy`。

### Secret 加密密钥在线无损轮换

自动执行 etcd 仲裁健康检查与快照备份，生成新的 32 字节 `aesgcm` 密钥，双密钥串行滚动重启 `kube-apiserver`，全量重加密所有命名空间的 Secret，最后摘除旧密钥：

```bash
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml
```

### 组件版本与校验和升级

一键更新版本号并拉取官方 `amd64`/`arm64` SHA256，原子同步至 `versions.yaml`、`Makefile`、`scripts/download.sh` 与 `salt/pillar/local/*`：

```bash
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

`make lint` 会拦截跨文件的版本号或校验和不一致。

### 集群滚动升级

完成版本与校验和更新后，先预览差异再执行滚动升级：

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml
```

`orch.upgrade` 先检查 etcd 仲裁健康状态再落盘快照，随后逐台升级 etcd 并在相邻成员之间强制执行 `etcdctl endpoint health` 与 `endpoint status` 门禁，再串行（`batch: 1`）升级控制面，逐台对 worker 完成 `cordon`、`drain`、升级、等待 `Ready` 与 `uncordon`，最后更新 CoreDNS、清理 `update_in_progress` 标志并刷新 `/etc/motd`。

### 扩容新工作节点

在 `inventory/cluster.yaml` 的 `nodes` 中追加新节点（例如 `worker03`），执行：

```bash
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
```

脚本仅对 `worker03` 执行预检、Salt 引导、显式验收与 `orch.add-node`，随后自动刷新全集群 `/etc/hosts`、静态 Pod CIDR 路由与 `/etc/motd`。

### 安全下线节点

```bash
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

`orch.remove-node` 自动完成 `cordon` 与 `drain`、停止 Kubernetes 与 etcd 服务、移除 etcd 成员（如包含 `etcd` 角色）、执行 `kubectl delete node`、吊销 Salt 公钥并清理 Mine 缓存，最后刷新剩余节点的 `/etc/hosts`、路由与 `/etc/motd`。完成后从 `inventory/cluster.yaml` 删除对应条目。

### 证书自动续签与强制轮换

业务叶证书有效期 365 天，默认剩余不足 90 天时自动续签。两种模式均先校验 etcd 仲裁健康状态。

```bash
# 仅续签剩余有效期不超过 90 天的叶证书
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# 强制立即滚动轮换全部业务叶证书
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml rotate-certs --force
```

### etcd 备份与灾难恢复

每台 `roles:etcd` 节点每日 UTC 02:00 由 `etcd-backup.timer` 落盘快照至 `/var/backups/etcd/`（权限 `0600`），立即校验 `snapshot status`，配置 `etcd.backup_s3_uri` 时同步上传对象存储（缺少 `aws` CLI 时直接报错退出）。

手动触发一次备份并执行无损临时目录恢复演练：

```bash
make deploy-backup INVENTORY=inventory/cluster.yaml
```

当 etcd 多数节点永久损坏时，按以下步骤使用最新快照恢复：

1. 在所有 `roles:etcd` 节点停止 `kube-apiserver` 与 `etcd`：`systemctl stop kube-apiserver etcd`。
2. 备份损坏的数据目录：`mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)`。
3. 在每个 `roles:etcd` 节点使用同一份 `snapshot.db` 恢复（替换 `<NAME>`、`<IP>` 与 `<INITIAL_CLUSTER>`）：

```bash
etcdctl snapshot restore /var/backups/etcd/snapshot.db \
  --data-dir=/var/lib/etcd \
  --name=<NAME> \
  --initial-cluster="<INITIAL_CLUSTER>" \
  --initial-cluster-token="k8s-prod-etcd-cluster" \
  --initial-advertise-peer-urls="https://<IP>:2380"
chown -R etcd:etcd /var/lib/etcd && chmod 0700 /var/lib/etcd
```

4. 在全部 etcd 节点启动 `systemctl start etcd`，确认 `etcdctl endpoint health --cluster` 全部健康后再启动 `systemctl start kube-apiserver`。

## 常见故障排查

- `preflight` 报 `IP not assigned to any interface`：确认目标节点静态 IP 与清单 `nodes[].ip` 一致，或在 `inventory/cluster.yaml` 中显式指定 `netiface`。
- `accept-keys` 等待节点公钥超时：检查节点到 Salt Master `4505-4506/TCP` 的连通性并排查节点 `/var/log/salt/minion`。
- `kube_proxy_mode: ipvs` 提示内核模块不可用：检查内核是否支持 `ip_vs` 模块，或将清单中的 `kube_proxy_mode` 改为 `iptables`。
- 工作节点无法访问控制面：在工作节点上检查 `systemctl status kube-apiserver-lb`、`journalctl -u kube-apiserver-lb` 及 `/etc/haproxy/kube-apiserver-lb.cfg` 中的后端列表。
- 编排日志位于 Salt Master 的 `/root/orch-deploy.log`、`/root/orch-upgrade.log`、`/root/orch-rotate-encryption-key.log` 与 `/var/log/salt/master`。
