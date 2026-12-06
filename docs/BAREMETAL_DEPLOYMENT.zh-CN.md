# 裸机部署与运维指南

[English](./BAREMETAL_DEPLOYMENT.md) | 简体中文

面向仅有 SSH 与 `sudo` 权限的 Ubuntu 24.04 / Rocky Linux 9 裸机服务器，部署、验证并维护 Kubernetes `v1.32.3` 集群。

## 集群拓扑

1. **三节点融合集群**（[inventory/cluster.example.yaml](../inventory/cluster.example.yaml)）：`salt` 运行 `salt`、`ca`、`kube-master`、`etcd`，`worker01`/`worker02` 运行 `kube-minion`、`etcd`，工作节点通过本地 HAProxy（`127.0.0.1:16443`）代理 API。
2. **六节点高可用集群**（[inventory/cluster-ha.example.yaml](../inventory/cluster-ha.example.yaml)）：独立 `salt-ca`（`salt`、`ca`）、3 个控制面 `master01..03`（`kube-master`、`etcd`）及工作节点（`kube-minion`），支持 `lb_mode: local`（节点本地 HAProxy）或 `lb_mode: external`（外部 VIP）。

## 前置条件

- **操作机**：已安装 `bash`、`ssh`、`rsync`、`curl`、`make` 和带 `pyyaml` 的 `python3`（或 `uv`）；具备目标节点 `root` 或免密 `sudo` SSH 密钥登录权限。
- **目标服务器**：Ubuntu 24.04 LTS 或 Rocky/AlmaLinux/RHEL 9（`amd64`/`arm64`），最低 2 vCPU / 2 GiB 内存 / `/` 可用空间 10 GiB（生产建议控制面 4c/8GiB+、工作节点 8c/16GiB+，`/var/lib/etcd` 挂载独立 SSD/NVMe），具备 `mine_subnet_cidr` 内静态 IP，时钟偏差 <= 30 秒。

### 防火墙端口矩阵

| 端口 | 来源 | 目标 | 用途 |
| --- | --- | --- | --- |
| `22/TCP` | 操作机 | 全部节点 | SSH 初始化与同步 |
| `4505-4506/TCP` | 全部节点 | `roles:salt` | Salt Master 事件总线与文件服务 |
| `6443/TCP` | 全部节点、操作机、LB | `roles:kube-master` | `kube-apiserver` HTTPS API |
| `2379-2380/TCP` | `roles:etcd`、`roles:kube-master` | `roles:etcd` | etcd 客户端与 Raft 通信 |
| `10250/TCP` | `roles:kube-master` | `roles:kube-minion` | Kubelet API |
| `30000-32767/TCP,UDP` | 客户端 | `roles:kube-minion` | NodePort 服务 |
| `8472/UDP` | `roles:kube-minion` | `roles:kube-minion` | Cilium VXLAN（仅 Cilium 模式） |

`kube-controller-manager`（`10257`）、`kube-scheduler`（`10259`）、HAProxy（`16443`）与 etcd 指标端口（`2381`）默认仅监听 `127.0.0.1`。

## 一键部署

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# 按实际环境修改 env、arch、ssh、network（mine_subnet_cidr、api_vip、lb_mode、cni_plugin）与 nodes
make deploy INVENTORY=inventory/cluster.yaml
```

`make deploy` 依次执行 8 个快速失败阶段：`preflight`（并发硬件/时钟/网卡/内核模块检查）、`render`（清单校验、Pillar 渲染、SHA256 校验下载、`make lint`、构建 `./dist`）、`bootstrap`（主机名、关闭 swap、安装固定版本 Salt 3008 LTS）、`sync`（`rsync` 到 `/srv`）、`accept-keys`（显式签收密钥并收敛 `salt.master`/`salt.minion`）、`orchestrate`（`orch.kubernetes`）、`verify`（KTHW 冒烟测试与 etcd 恢复演练）、`fetch-kubeconfig`（导出 `0600` 权限 `~/.kube/salt-kube-lite-<env>.config`）。

如需变更前预览，可分步执行 `preflight`、`render`、`bootstrap`、`sync`、`accept-keys` 与 `make deploy-plan INVENTORY=inventory/cluster.yaml`，确认无误后再执行 `orchestrate`、`verify` 与 `fetch-kubeconfig`。

## 离线 / 隔离网络部署

```bash
# 联网机器打包带 SHA256SUMS 的离线包：
make offline-bundle ARCH=amd64 env=prod

# 内网堡垒机（inventory/cluster.yaml 配置 private_registry，目标机配置内网 OS/Salt 镜像源）：
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml deploy \
  --offline-bundle salt-kube-lite-offline-prod-amd64.tar.gz
```

## Day-2 运维操作

```bash
# 健康检查、证书过期审计与版本/配置漂移检测
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml
make deploy-drift INVENTORY=inventory/cluster.yaml

# 三层持续期望状态收敛：预览全量配置漂移，或带 etcd 健康门禁与 batch: 1 串行强制收敛
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml enforce --test
make deploy-enforce INVENTORY=inventory/cluster.yaml

# aesgcm Secret 加密密钥零停机在线轮换
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml

# 更新 versions.yaml 与 Pillar 中的版本/SHA256 后执行滚动升级
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml

# 扩容工作节点（先追加到 inventory/cluster.yaml）或安全排空下线节点
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02

# 续签临期证书（<=90 天）或强制立即滚动轮换
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml rotate-certs --force

# 手动触发 etcd 快照并执行无损恢复演练
make deploy-backup INVENTORY=inventory/cluster.yaml
```

所有变更类编排（`upgrade`、`rotate-certs`、`rotate-encryption-key`）在修改任何节点前均先执行 etcd 仲裁健康门禁。

## etcd 灾备恢复

每个 `roles:etcd` 节点每日 UTC 02:00 通过 `etcd-backup.timer` 落盘快照至 `/var/backups/etcd/`（`0600` 权限，配置 `etcd.backup_s3_uri` 时自动上传 S3）。多数节点损坏导致仲裁丢失时：

1. 在所有 `roles:etcd` 节点停止服务并移走损坏数据目录：
   `systemctl stop kube-apiserver etcd && mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)`
2. 在所有成员上用同一份已校验的 `snapshot.db` 执行恢复：
   ```bash
   etcdctl snapshot restore /var/backups/etcd/snapshot.db \
     --data-dir=/var/lib/etcd --name=<NAME> \
     --initial-cluster="<INITIAL_CLUSTER>" \
     --initial-cluster-token="k8s-prod-etcd-cluster" \
     --initial-advertise-peer-urls="https://<IP>:2380"
   chown -R etcd:etcd /var/lib/etcd && chmod 0700 /var/lib/etcd
   ```
3. 启动全部成员 `etcd`，确认 `etcdctl endpoint health --cluster` 全部健康后再启动 `kube-apiserver`。

## 故障排查

- `IP not assigned to any interface`：确认 `nodes[].ip` 与网卡实际 IP 一致，或显式指定 `netiface`。
- `accept-keys` 超时：检查节点到 `roles:salt` 的 `4505-4506/TCP` 连通性与 `/var/log/salt/minion`。
- 工作节点连不上 API Server：检查 `systemctl status kube-apiserver-lb` 与 `/etc/haproxy/kube-apiserver-lb.cfg`。
- 编排日志位于 Salt Master 的 `/root/orch-*.log` 与 `/var/log/salt/master`。
