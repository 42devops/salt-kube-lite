# 裸金属服务器从零部署手册

本手册说明如何从全新裸金属 Linux 服务器（仅具备 SSH 与 `sudo` 权限）自动部署 Kubernetes `v1.32.3` 集群，并执行验收与 Day-2 运维。

## 架构与推荐拓扑

部署器支持两种常见拓扑，通过同一份清单文件驱动。

1. 3 节点融合集群（参考 [inventory/cluster.example.yaml](../inventory/cluster.example.yaml)）
   - `salt` 节点承载 `salt`、`ca`、`kube-master`、`etcd`。
   - `worker01` 与 `worker02` 承载 `kube-minion`、`etcd`。
   - 默认启用 `lb_mode: local`，每个 worker 通过本机 `kube-apiserver-lb`（`127.0.0.1:16443`）转发控制面流量，无需额外硬件负载均衡器。

2. 6 节点生产高可用集群（参考 [inventory/cluster-ha.example.yaml](../inventory/cluster-ha.example.yaml)）
   - `salt-ca` 独立承载 `salt` 与 `ca` 角色，与业务工作负载物理隔离。
   - `master01`、`master02`、`master03` 承载 `kube-master` 与 3 节点 `etcd`（建议挂载独立 NVMe/SSD 磁盘到 `/var/lib/etcd`）。
   - `worker01`、`worker02` 及更多节点承载 `kube-minion`。
   - 可选 `lb_mode: local`（零外部单点）或 `lb_mode: external`（前端对接 Keepalived+HAProxy、F5 或云四层 LB 的 `api_vip`）。

## 前置条件

### 操作机（跳板机 / 运维本机）

- 已安装 `bash`、`ssh`、`rsync`、`curl`、`make`、`python3`（含 `pyyaml` 或 `uv`）。
- 可通过 SSH 免密登录全部目标服务器，且对应账号为 `root` 或具备无密码 `sudo` 权限。

### 目标裸金属服务器

- 操作系统支持 Ubuntu 24.04 LTS（推荐）、Ubuntu 22.04 LTS 或 Rocky Linux / AlmaLinux / RHEL 9（`amd64` 或 `arm64`）。
- 单节点最低配置为 2 核 CPU、2 GiB 内存、20 GiB 可用根分区空间。生产环境建议控制面使用 4 核 8 GiB、工作节点使用 8 核 16 GiB 以上配置，并为 etcd 挂载独立低延迟 SSD。
- 节点间时钟偏差小于 30 秒，且各节点主网卡已配置好同一内网网段（`network.mine_subnet_cidr`）的静态 IPv4 地址。

### 防火墙端口矩阵

| 端口 / 协议 | 来源 | 目标 | 用途 |
| --- | --- | --- | --- |
| `22/TCP` | 操作机 | 全部节点 | SSH 引导、分发与运维 |
| `4505-4506/TCP` | 全部节点 | `roles:salt` | Salt Master 事件总线与文件服务 |
| `6443/TCP` | 全部节点、操作机、LB | `roles:kube-master` | `kube-apiserver` HTTPS API |
| `2379-2380/TCP` | `roles:etcd`、`roles:kube-master` | `roles:etcd` | etcd 客户端与 Raft 节点间通信 |
| `10250/TCP` | `roles:kube-master` | `roles:kube-minion` | Kubelet API（`exec`/`logs`/探针） |
| `30000-32767/TCP,UDP` | 外部或内网客户端 | `roles:kube-minion` | Kubernetes NodePort 服务 |
| `8472/UDP`（仅 Cilium VXLAN） | `roles:kube-minion` | `roles:kube-minion` | Cilium 跨节点隧道封装 |
| `127.0.0.1:16443/TCP` | 本机 | 本机 worker | `kube-apiserver-lb` 本地四层代理 |
| `127.0.0.1:2381/TCP` | 本机 | 本机 etcd | etcd Prometheus 指标端点 |

`kube-controller-manager`（`10257`）与 `kube-scheduler`（`10259`）默认绑定 `127.0.0.1`，不对外暴露。

## 从零一键部署流程

### 第 1 步：编写集群清单

从示例模板复制清单文件（`inventory/cluster.yaml` 已加入 `.gitignore`，不会误提交私密内网 IP）：

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# 6 节点生产 HA 可改用：
# cp inventory/cluster-ha.example.yaml inventory/cluster.yaml
```

按实际机房环境修改 `inventory/cluster.yaml` 中的核心字段：

- `env`：环境名（如 `prod`），决定生成 `pillar/<env>/` 与 `saltenv=<env>`。
- `arch`：目标服务器架构（`amd64` 或 `arm64`）。
- `ssh`：登录用户、端口、私钥路径与是否启用 `sudo`（`become: true`）。
- `network`：`mine_subnet_cidr`（节点内网网段）、`api_vip`、`api_fqdn`、`lb_mode`（`local` 或 `external`）、`cni_plugin`（`bridge` 或 `cilium`）与 `kube_proxy_mode`（`ipvs` 或 `iptables`）。
- `nodes`：节点主机名、内网 IP、SSH 地址与角色列表。`netiface` 留空时由预检和引导阶段自动按 IP 反查网卡；`pod_cidr` 留空时由生成器自动从 `cluster_cidr` 切分不重叠的 `/24` 网段。

### 第 2 步：执行一键全自动部署

```bash
make deploy INVENTORY=inventory/cluster.yaml
```

该命令自动依次执行以下 8 个阶段，任何阶段失败会立即中止并返回非零退出码：

1. `preflight`：并行 SSH 检查全部节点的 OS、CPU、内存、磁盘、时钟偏差、目标 IP 对应网卡，以及 `overlay`、`br_netfilter`、`ip_vs` 内核模块。
2. `render`：校验清单并生成 `pillar/<env>/*`，并行下载并校验全部 GA 组件二进制的 SHA256，运行 `make lint`，最后构建 `./dist`。
3. `bootstrap`：并行 SSH 设置主机名、禁用 swap、写入 Salt Master 初始 `/etc/hosts`、安装固定版本 Salt `3008` LTS、写入 `/etc/salt/grains` 与 `x509_v2` 配置，并启动 `salt-master`（`open_mode: False`、`auto_accept: False`）与 `salt-minion`。
4. `sync`：通过 `rsync -az --delete` 将 `./dist/` 增量同步到 Salt Master 的 `/srv/`。
5. `accept-keys`：等待并打印清单内节点的公钥指纹，逐台执行 `salt-key -y -a`，收敛 `salt.master` 与 `salt.minion`，按 `MainPID` 变更等待重启完成，再确认全部节点 `test.ping` 通过。
6. `orchestrate`：在 Salt Master 执行 `salt-run state.orchestrate orch.kubernetes saltenv=<env>`。编排依次完成基础包、NTP、CA 与按角色隔离的 365 天 TLS 证书、动态 `aesgcm` Secret 加密密钥、8 GiB 配额 etcd 集群、控制面、本地 L4 代理、工作节点、网络、CoreDNS 以及各节点 `/etc/motd` 更新。
7. `verify`：在主控制面运行 `scripts/smoke-test.sh`（节点就绪、`aesgcm` 加密落盘、CoreDNS、nginx Deployment、`exec`/`logs`、NodePort HTTP 200），并校验控制面监听、etcd 备份与无损恢复演练等生产不变量。
8. `fetch-kubeconfig`：在主控制面运行 `kubectl config view --raw --flatten`，导出内嵌证书的便携式 `admin.kubeconfig` 到 `~/.kube/salt-kube-lite-<env>.config`（权限 `0600`），并将 API 地址替换为 `https://<api_vip>:<apiserver_port>`。

### 第 3 步：验证操作机访问

```bash
export KUBECONFIG=~/.kube/salt-kube-lite-prod.config
kubectl get nodes -o wide
kubectl get pods -A
```

## 分阶段执行与变更审批

生产环境首次部署或变更前，也可按单阶段可控执行并在编排前先跑 Dry-Run 预览：

```bash
make preflight INVENTORY=inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml bootstrap
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml sync
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml accept-keys

# 变更前先跑 Dry-Run 审查差异
make deploy-plan INVENTORY=inventory/cluster.yaml

# 确认无误后执行正式编排、验证并拉取 kubeconfig
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml orchestrate
make deploy-verify INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml fetch-kubeconfig
```

## 离线 / 无外网机房部署

1. 在可联网机器上打包离线制品（自动下载校验全部二进制并构建 `./dist`，生成 `SHA256SUMS`）：

```bash
make offline-bundle ARCH=amd64 env=prod
# 输出：salt-kube-lite-offline-prod-amd64.tar.gz
```

2. 将仓库代码与 `salt-kube-lite-offline-prod-amd64.tar.gz` 拷贝至内网跳板机，并在 `inventory/cluster.yaml` 中设置 `private_registry`（指向内网 Harbor / 镜像仓库，预先同步 `registry.k8s.io/coredns/coredns:v1.11.3` 与业务基础镜像）。
3. 离线机房节点需预先配置内网 APT/RPM 镜像源（包含 Ubuntu/Rocky 基础包与 Salt 3008 包），随后执行：

```bash
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml deploy \
  --offline-bundle salt-kube-lite-offline-prod-amd64.tar.gz
```

## Day-2 生产运维操作

全部 Day-2 操作均直接复用同一份 `inventory/cluster.yaml`。

### 集群巡检与证书审计（Salt 原生模块）

部署完成后，各节点 `/etc/motd` 自动展示当前环境、角色、硬件、Kubernetes 版本、集群拓扑与对应角色常用命令。操作机可直接调用 Salt 模块 `sklite` 巡检全集群服务与证书有效期：

```bash
# 检查全集群各节点按角色划分的 systemd 服务、Swap 与 br_netfilter 状态
make deploy-health INVENTORY=inventory/cluster.yaml

# 审计全集群 /etc/pki/*.crt 证书剩余有效期（默认 90 天告警）
make deploy-certs INVENTORY=inventory/cluster.yaml
```

若需在无物理机时先在本机预演完整裸金属部署与 Day-2 流程，可直接启动内置 3 节点 systemd + SSH 本地实验环境（自动识别 Docker 或 Podman，支持 `LAB_OS=ubuntu24` 与 `LAB_OS=rocky9`）：

```bash
# 一键全流程自动预演并清理（支持 ubuntu24 与 rocky9）
make lab-e2e
LAB_OS=rocky9 make lab-e2e

# 验证第 4 节点在线扩缩容 + Secret 加密密钥无损轮换 + 3 控制面 HA 故障切换
make lab-scale
make lab-ha-failover

# 或分步交互调试（支持 make lab-ssh 登录查看 MOTD）
make lab-up && make lab-deploy
make lab-ssh
make lab-down
```

如需验证独立内核特性（如 `ip_vs` 内核模块或真实 `chrony` 时钟同步），可用 Lima 或 Multipass 创建 3 台 Ubuntu 24.04 / Rocky 9 虚拟机，将 IP 填入 `inventory/cluster.yaml` 后执行相同的 `make deploy`。

### Secret 加密密钥在线无损轮换

执行以下命令在集群不停服的情况下生成新 32 字节 `aesgcm` 密钥、双密钥滚动重启 `kube-apiserver`、全量重加密 Secret 并摘除旧密钥（轮换前自动触发 etcd 快照备份）：

```bash
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml
```

### 组件版本与校验和升级

全部组件版本与 `amd64`/`arm64` SHA256 统一维护在仓库根目录的 `versions.yaml`。升级版本时运行：

```bash
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

脚本自动拉取官方校验和并原子同步至 `Makefile`、`scripts/download.sh` 与 `pillar/local/*`，`make lint` 会自动阻止各文件间的版本或哈希漂移。

### 集群滚动升级

更新 `Makefile`、`scripts/download.sh` 或 Pillar 中的目标版本与 SHA256 后，执行：

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml
```

`deploy-upgrade` 重新渲染并同步 `./dist`，随后执行 `orch.upgrade`。编排先触发升级前 etcd 快照，再逐台升级 etcd 与控制面，逐台对 worker 依次完成 `cordon`、`drain`、组件升级、等待 Ready 与 `uncordon`，最后更新 CoreDNS。

### 扩容新工作节点

在 `inventory/cluster.yaml` 的 `nodes` 中追加新节点（例如 `worker03`），运行：

```bash
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
```

脚本只对 `worker03` 执行预检、Salt 引导、显式验收与 `orch.add-node`，并自动刷新集群 `/etc/hosts` 和静态路由，不影响存量健康节点。

### 安全下线节点

```bash
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

编排自动完成 `cordon`/`drain`、停服、从 etcd 移除成员（若含 `etcd` 角色）、`kubectl delete node`、吊销 Salt 公钥以及刷新剩余节点路由。下线完成后从 `inventory/cluster.yaml` 删除对应条目。

### 证书自动续签与手动轮换

业务证书有效期为 365 天，`days_remaining` 默认为 90 天。日常续签或紧急轮换执行：

```bash
# 仅续签剩余有效期不足 90 天的证书
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# 强制立即轮换全部节点与控制面业务证书
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml rotate-certs --force
```

### etcd 备份与灾难恢复

每个 `roles:etcd` 节点默认每日 02:00 由 `etcd-backup.timer` 落盘快照至 `/var/backups/etcd/`（权限 `0600`），落盘后立即校验 `snapshot status`，配置 `etcd.backup_s3_uri` 时自动上传对象存储。

手动触发一次备份并执行无损临时目录恢复演练：

```bash
make deploy-backup INVENTORY=inventory/cluster.yaml
```

全集群 etcd 不可用时，按以下步骤从最新快照恢复：

1. 在所有 `roles:etcd` 节点停止 `kube-apiserver` 与 `etcd`：`systemctl stop kube-apiserver etcd`。
2. 备份旧数据目录：`mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)`。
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

4. 依次在全部 etcd 节点启动 `systemctl start etcd`，确认 `etcdctl endpoint health --cluster` 全部健康后再启动 `systemctl start kube-apiserver`。

## 常见故障排查

- `preflight` 报 `IP not assigned to any interface`：检查目标节点静态 IP 是否与清单 `nodes[].ip` 一致，或在清单中显式指定 `netiface`。
- `accept-keys` 超时未收到节点公钥：检查节点到 Salt Master `4505-4506/TCP` 连通性及节点 `/var/log/salt/minion`。
- `kube_proxy_mode: ipvs` 报模块不可用：检查内核是否加载 `ip_vs` 系列模块，或将清单 `kube_proxy_mode` 改为 `iptables`。
- worker 无法访问控制面：在 worker 上检查 `systemctl status kube-apiserver-lb` 与 `/etc/nginx/kube-apiserver-lb.conf` 中的 upstream 列表。
- 编排日志位置：Salt Master 节点 `/root/orch-deploy.log`、`/root/orch-upgrade.log` 与 `/var/log/salt/master`。
