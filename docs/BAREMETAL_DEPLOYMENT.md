# Bare-metal deployment guide

English | [简体中文](./BAREMETAL_DEPLOYMENT.zh-CN.md)

Deploy, verify, and operate Kubernetes `v1.32.3` on bare-metal Ubuntu 24.04 or Rocky Linux 9 servers with SSH and `sudo` access.

## Topologies

1. **Three-node converged** ([inventory/cluster.example.yaml](../inventory/cluster.example.yaml)): `salt` (`salt`, `ca`, `kube-master`, `etcd`) plus `worker01` and `worker02` (`kube-minion`, `etcd`) with local HAProxy L4 proxy (`127.0.0.1:16443`).
2. **Six-node HA** ([inventory/cluster-ha.example.yaml](../inventory/cluster-ha.example.yaml)): dedicated `salt-ca` (`salt`, `ca`), three `master01..03` (`kube-master`, `etcd`), and workers (`kube-minion`), using either `lb_mode: local` (per-worker HAProxy) or `lb_mode: external` (external VIP).

## Prerequisites

- **Operator host**: `bash`, `ssh`, `rsync`, `curl`, `make`, and `python3` with `pyyaml` (or `uv`); key-based SSH to all nodes as `root` or passwordless `sudo`.
- **Target servers**: Ubuntu 24.04 LTS or Rocky/AlmaLinux/RHEL 9 (`amd64`/`arm64`), at least 2 vCPU, 2 GiB RAM, 10 GiB free on `/` (production: 4c/8GiB+ for masters, 8c/16GiB+ for workers, SSD/NVMe for `/var/lib/etcd`), static IP inside `mine_subnet_cidr`, clock skew <= 30s.

### Firewall ports

| Port | Source | Destination | Purpose |
| --- | --- | --- | --- |
| `22/TCP` | Operator | All nodes | SSH bootstrap and sync |
| `4505-4506/TCP` | All nodes | `roles:salt` | Salt Master bus and fileserver |
| `6443/TCP` | All nodes, operator, LB | `roles:kube-master` | `kube-apiserver` HTTPS |
| `2379-2380/TCP` | `roles:etcd`, `roles:kube-master` | `roles:etcd` | etcd client and Raft peer |
| `10250/TCP` | `roles:kube-master` | `roles:kube-minion` | Kubelet API |
| `30000-32767/TCP,UDP` | Clients | `roles:kube-minion` | NodePort Services |
| `8472/UDP` | `roles:kube-minion` | `roles:kube-minion` | Cilium VXLAN (Cilium only) |

`kube-controller-manager` (`10257`), `kube-scheduler` (`10259`), HAProxy (`16443`), and etcd metrics (`2381`) bind to `127.0.0.1`.

## Deploy

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# Edit env, arch, ssh, network (mine_subnet_cidr, api_vip, lb_mode, cni_plugin), and nodes.
make deploy INVENTORY=inventory/cluster.yaml
```

`make deploy` runs 8 fail-fast stages: `preflight` (parallel SSH hardware/clock/NIC/module checks), `render` (inventory validation, pillar render, SHA256-verified binary download, `make lint`, `./dist`), `bootstrap` (hostnames, swapoff, Salt 3008 LTS install), `sync` (`rsync` to `/srv`), `accept-keys` (explicit `salt-key -y -a`, converge `salt.master`/`salt.minion`), `orchestrate` (`orch.kubernetes`), `verify` (KTHW smoke test + etcd restore drill), and `fetch-kubeconfig` (`~/.kube/salt-kube-lite-<env>.config`, mode `0600`).

For staged change review, run `preflight`, `render`, `bootstrap`, `sync`, `accept-keys`, then `make deploy-plan INVENTORY=inventory/cluster.yaml` before `orchestrate`, `verify`, and `fetch-kubeconfig`.

## Air-gapped deployment

```bash
# On an internet-connected host:
make offline-bundle ARCH=amd64 env=prod

# On the internal bastion (with private_registry set in inventory/cluster.yaml and internal OS/Salt mirrors):
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml deploy \
  --offline-bundle salt-kube-lite-offline-prod-amd64.tar.gz
```

## Day-2 operations

```bash
# Health, certificate expiry, and binary/config drift audits
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml
make deploy-drift INVENTORY=inventory/cluster.yaml

# Three-tier continuous enforcement: preview full config diffs or enforce serially (etcd health gate + batch: 1)
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml enforce --test
make deploy-enforce INVENTORY=inventory/cluster.yaml

# Online zero-downtime aesgcm Secret encryption key rotation
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml

# Bump versions and SHA256s in versions.yaml + pillars, then run rolling upgrade
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml

# Scale out a worker (add it to inventory/cluster.yaml first) or drain and remove a node
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02

# Renew expiring leaf certs (<=90d) or force immediate rolling rotation
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml rotate-certs --force

# On-demand etcd snapshot and non-destructive restore drill
make deploy-backup INVENTORY=inventory/cluster.yaml
```

All destructive Day-2 orchestrations (`upgrade`, `rotate-certs`, `rotate-encryption-key`) verify etcd quorum health before modifying any host.

## etcd disaster recovery

Every `roles:etcd` node runs `etcd-backup.timer` daily at 02:00 UTC (`/var/backups/etcd/`, mode `0600`, optional S3 upload via `etcd.backup_s3_uri`). To recover from complete quorum loss:

1. On every `roles:etcd` node, stop services and move the broken data directory aside:
   `systemctl stop kube-apiserver etcd && mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)`
2. Restore the same verified `snapshot.db` on every member:
   ```bash
   etcdctl snapshot restore /var/backups/etcd/snapshot.db \
     --data-dir=/var/lib/etcd --name=<NAME> \
     --initial-cluster="<INITIAL_CLUSTER>" \
     --initial-cluster-token="k8s-prod-etcd-cluster" \
     --initial-advertise-peer-urls="https://<IP>:2380"
   chown -R etcd:etcd /var/lib/etcd && chmod 0700 /var/lib/etcd
   ```
3. Start `etcd` on all members, confirm `etcdctl endpoint health --cluster`, then start `kube-apiserver`.

## Troubleshooting

- `IP not assigned to any interface`: match `nodes[].ip` to the host IP or set `netiface` explicitly.
- `accept-keys` times out: verify `4505-4506/TCP` to `roles:salt` and check `/var/log/salt/minion`.
- Worker cannot reach API server: inspect `systemctl status kube-apiserver-lb` and `/etc/haproxy/kube-apiserver-lb.cfg`.
- Orchestration logs live on the Salt Master under `/root/orch-*.log` and `/var/log/salt/master`.
