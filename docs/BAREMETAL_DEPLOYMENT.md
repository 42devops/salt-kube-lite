# Bare-metal deployment guide

English | [简体中文](./BAREMETAL_DEPLOYMENT.zh-CN.md)

This guide explains how to deploy, verify, and operate a Kubernetes `v1.32.3` cluster on bare-metal Linux servers that have only SSH and `sudo` access.

## Topologies

One inventory file drives either topology.

1. Three-node converged cluster (see [inventory/cluster.example.yaml](../inventory/cluster.example.yaml))
   - `salt` runs `salt`, `ca`, `kube-master`, and `etcd`.
   - `worker01` and `worker02` run `kube-minion` and `etcd`.
   - `lb_mode: local` runs HAProxy (`kube-apiserver-lb` on `127.0.0.1:16443`) on each worker with active TCP health checks, requiring no external load balancer.

2. Six-node high-availability cluster (see [inventory/cluster-ha.example.yaml](../inventory/cluster-ha.example.yaml))
   - `salt-ca` runs `salt` and `ca`, isolated from Kubernetes workloads.
   - `master01`, `master02`, and `master03` run `kube-master` and a three-node `etcd` quorum (mount a dedicated SSD or NVMe volume at `/var/lib/etcd`).
   - `worker01`, `worker02`, and additional nodes run `kube-minion`.
   - Set `lb_mode` to `local` (per-worker HAProxy) or `external` (front-end `api_vip` backed by Keepalived, HAProxy, F5, or a cloud L4 load balancer).

## Prerequisites

### Operator workstation or bastion host

- Installed tools: `bash`, `ssh`, `rsync`, `curl`, `make`, and `python3` with `pyyaml` (or `uv`).
- Passwordless SSH key access to every target server as `root` or as a user with passwordless `sudo`.

### Target bare-metal servers

- Supported OS: Ubuntu 24.04 LTS (recommended), Ubuntu 22.04 LTS, or Rocky Linux / AlmaLinux / RHEL 9 (`amd64` or `arm64`).
- Minimum per node: 2 vCPUs, 2 GiB RAM, and 20 GiB free space on `/`. For production, allocate at least 4 vCPUs and 8 GiB RAM for control-plane nodes, 8 vCPUs and 16 GiB RAM for workers, and a dedicated low-latency SSD for `/var/lib/etcd`.
- Clock skew between the operator host and every server must stay within 30 seconds. Each server must have a static IPv4 address inside `network.mine_subnet_cidr`.

### Firewall port matrix

| Port and protocol | Source | Destination | Purpose |
| --- | --- | --- | --- |
| `22/TCP` | Operator host | All nodes | SSH bootstrap, sync, and operations |
| `4505-4506/TCP` | All nodes | `roles:salt` | Salt Master event bus and file server |
| `6443/TCP` | All nodes, operator host, LB | `roles:kube-master` | `kube-apiserver` HTTPS API |
| `2379-2380/TCP` | `roles:etcd`, `roles:kube-master` | `roles:etcd` | etcd client API and Raft peer traffic |
| `10250/TCP` | `roles:kube-master` | `roles:kube-minion` | Kubelet API (`exec`, `logs`, probes) |
| `30000-32767/TCP,UDP` | External or LAN clients | `roles:kube-minion` | Kubernetes NodePort Services |
| `8472/UDP` (Cilium VXLAN only) | `roles:kube-minion` | `roles:kube-minion` | Cilium VXLAN overlay traffic |
| `127.0.0.1:16443/TCP` | Local host | Local worker | HAProxy `kube-apiserver-lb` local L4 proxy |
| `127.0.0.1:2381/TCP` | Local host | Local etcd | etcd health and Prometheus metrics endpoint |

`kube-controller-manager` (`10257`) and `kube-scheduler` (`10259`) bind to `127.0.0.1` by default and accept no external traffic.

## Deployment procedure

### Step 1: create the cluster inventory

Copy an example inventory. `inventory/cluster.yaml` is listed in `.gitignore` so private IPs stay out of Git.

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# Or for a 6-node HA cluster:
# cp inventory/cluster-ha.example.yaml inventory/cluster.yaml
```

Update these fields in `inventory/cluster.yaml`:

- `env`: Environment name (for example `prod`). Controls `salt/pillar/<env>/` and `saltenv=<env>`.
- `arch`: Target CPU architecture (`amd64` or `arm64`).
- `ssh`: Login user, port, private key path, and `become: true` when using `sudo`.
- `network`: `mine_subnet_cidr`, `api_vip`, `api_fqdn`, `lb_mode` (`local` or `external`), `cni_plugin` (`bridge` or `cilium`), and `kube_proxy_mode` (`ipvs` or `iptables`).
- `nodes`: Hostname, private IP, SSH endpoint, and role list. Leave `netiface` empty to detect the NIC by IP during preflight and bootstrap. Leave `pod_cidr` empty to allocate non-overlapping `/24` subnets automatically from `cluster_cidr`.

### Step 2: run the deployment

```bash
make deploy INVENTORY=inventory/cluster.yaml
```

This command runs eight stages and exits immediately on any failure:

1. `preflight`: Checks OS, CPU, RAM, disk space, clock skew, private NIC, and `overlay`, `br_netfilter`, and `ip_vs` kernel modules across all nodes in parallel over SSH (using `ControlMaster` connection reuse).
2. `render`: Validates the inventory, renders `salt/pillar/<env>/*`, downloads and verifies SHA256 checksums for all GA binaries, runs `make lint`, and builds `./dist`.
3. `bootstrap`: Sets hostnames, disables swap, seeds the Salt Master entry in `/etc/hosts`, installs pinned Salt `3008` LTS packages, writes `/etc/salt/grains`, `/etc/salt/master.d/master.conf` (`open_mode: False`, `auto_accept: False`, `timeout: 300`), and `/etc/salt/minion.d/minion.conf`, and starts Salt services in parallel.
4. `sync`: Pushes `./dist/` to `/srv/` on the Salt Master with `rsync -a --inplace --delete`.
5. `accept-keys`: Prints key fingerprints for inventory nodes, runs `salt-key -y -a`, converges `salt.master` and `salt.minion` (restarting asynchronously only when configuration changes), syncs custom modules, and updates Salt Mine.
6. `orchestrate`: Runs `salt-run state.orchestrate orch.kubernetes saltenv=<env>`. Installs base packages, sysctl limits, `chrony`, the root CA, 365-day role-scoped TLS certificates, a 32-byte `aesgcm` Secret encryption key, the 8 GiB quota etcd cluster, hardened control-plane services (serially with `batch: 1`), HAProxy local L4 proxies, worker nodes, CNI networking, CoreDNS with a `PodDisruptionBudget` and anti-affinity, and `/etc/motd`.
7. `verify`: Runs `scripts/smoke-test.sh` on the primary control plane (node readiness, `aesgcm` Secret encryption in etcd, CoreDNS, `nginx:1.27-alpine` Deployment, `kubectl exec` and `logs`, NodePort HTTP 200) and verifies control-plane bindings, etcd timers, and a non-destructive etcd snapshot restore drill.
8. `fetch-kubeconfig`: Exports a flattened, portable `admin.kubeconfig` via `kubectl config view --raw --flatten` to `~/.kube/salt-kube-lite-<env>.config` (mode `0600`) and rewrites the server URL to `https://<api_vip>:<apiserver_port>`.

### Step 3: verify workstation access

```bash
export KUBECONFIG=~/.kube/salt-kube-lite-prod.config
kubectl get nodes -o wide
kubectl get pods -A
```

## Staged execution and change review

To review changes before applying them in production, run each phase explicitly and inspect the dry-run plan before orchestration:

```bash
make preflight INVENTORY=inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml bootstrap
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml sync
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml accept-keys

# Review state diffs before modifying the cluster
make deploy-plan INVENTORY=inventory/cluster.yaml

# Run orchestration, verification, and kubeconfig export
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml orchestrate
make deploy-verify INVENTORY=inventory/cluster.yaml
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml fetch-kubeconfig
```

## Air-gapped and offline deployment

1. On a host with internet access, build a self-contained bundle with `SHA256SUMS`:

```bash
make offline-bundle ARCH=amd64 env=prod
# Output: salt-kube-lite-offline-prod-amd64.tar.gz
```

2. Copy this repository and `salt-kube-lite-offline-prod-amd64.tar.gz` to your internal bastion host. Set `private_registry` in `inventory/cluster.yaml` to your internal registry containing `coredns:v1.11.3` and workload base images.
3. Point target servers at internal APT or RPM mirrors carrying Ubuntu or Rocky base packages, `haproxy`, and Salt `3008` LTS packages, then run:

```bash
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml deploy \
  --offline-bundle salt-kube-lite-offline-prod-amd64.tar.gz
```

## Day-2 operations

All Day-2 commands reuse the same `inventory/cluster.yaml` file.

### Health, certificate, and drift audits

Every node renders `/etc/motd` with its environment, roles, hardware, Kubernetes version, cluster topology, and role-specific commands. Run cluster-wide audits from the operator host via the `sklite` Salt module:

```bash
# Verify systemd units, swap, br_netfilter, disk usage, and live L4/L7 probes
make deploy-health INVENTORY=inventory/cluster.yaml

# Audit /etc/pki/*.crt and the CA anchor (default 90-day warning threshold)
make deploy-certs INVENTORY=inventory/cluster.yaml

# Compare running binary versions against Pillar targets and detect stuck orchestration flags
make deploy-drift INVENTORY=inventory/cluster.yaml
```

### Local rehearsal before touching production

Test changes locally on systemd + SSH containers (Docker or Podman) using the exact same `deploy-baremetal.sh` pipeline:

```bash
# Full 3-node deploy, Day-2 checks, and teardown on Ubuntu 24.04 or Rocky Linux 9
make lab-e2e
LAB_OS=rocky9 make lab-e2e

# Online Secret encryption key rotation + live 4th-node scale-out and removal
make lab-scale

# 4-node 3-master HA cluster + primary apiserver outage and worker HAProxy failover
make lab-ha-failover

# Interactive lab session
make lab-up && make lab-deploy
make lab-ssh
make lab-down
```

To test kernel features that require an isolated kernel (such as `ip_vs` or a live `chrony` daemon), boot three Ubuntu 24.04 or Rocky 9 VMs in Lima or Multipass, list their IPs in `inventory/cluster.yaml`, and run `make deploy`.

### Online Secret encryption key rotation

Generate a new 32-byte `aesgcm` key, roll `kube-apiserver` serially with both keys active, re-encrypt all Secrets across all namespaces, and retire the old key with zero downtime (preceded by an etcd quorum gate and snapshot backup):

```bash
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml
```

### Component version and checksum upgrades

Update versions and fetch official `amd64` and `arm64` SHA256 checksums into `versions.yaml`, `Makefile`, `scripts/download.sh`, and `salt/pillar/local/*`:

```bash
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

`make lint` blocks any version or checksum mismatch across files.

### Rolling cluster upgrade

After bumping component versions and checksums, preview and run the rolling upgrade:

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
make deploy-upgrade INVENTORY=inventory/cluster.yaml
```

`orch.upgrade` checks etcd quorum health before modifying any host, takes etcd snapshots, upgrades each etcd member one at a time with a post-upgrade `etcdctl endpoint health` and `endpoint status` gate between peers, rolls control-plane nodes serially (`batch: 1`), cordons, drains, upgrades, waits for `Ready`, and uncordons each worker serially, updates CoreDNS, clears `update_in_progress`, and refreshes `/etc/motd`.

### Scaling out a worker node

Append the new node (for example `worker03`) to `nodes` in `inventory/cluster.yaml` and run:

```bash
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
```

This runs preflight, Salt bootstrap, explicit key acceptance, and `orch.add-node` only for `worker03`, then refreshes `/etc/hosts`, static Pod CIDR routes, and `/etc/motd` across the cluster.

### Removing a node safely

```bash
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

`orch.remove-node` cordons and drains the node, stops Kubernetes and etcd units, removes the etcd member if applicable, runs `kubectl delete node`, deletes the Salt key and minion Mine cache, and refreshes `/etc/hosts`, routes, and `/etc/motd`. Remove the node entry from `inventory/cluster.yaml` afterward.

### Certificate renewal and forced rotation

Leaf certificates are valid for 365 days and renew automatically during rotation when fewer than 90 days remain. Both modes verify etcd quorum health first.

```bash
# Renew leaf certificates with <= 90 days remaining
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# Force immediate rolling rotation of all leaf certificates
./scripts/deploy-baremetal.sh -i inventory/cluster.yaml rotate-certs --force
```

### etcd backup and disaster recovery

Every `roles:etcd` node runs `etcd-backup.timer` daily at 02:00 UTC, writes snapshots to `/var/backups/etcd/` (mode `0600`), verifies `snapshot status`, and uploads to `etcd.backup_s3_uri` when set (failing loudly if `aws` is missing).

Run an on-demand backup and non-destructive restore drill:

```bash
make deploy-backup INVENTORY=inventory/cluster.yaml
```

To recover from complete etcd quorum loss using the latest verified snapshot:

1. Stop `kube-apiserver` and `etcd` on every `roles:etcd` node: `systemctl stop kube-apiserver etcd`.
2. Move the damaged data directory aside: `mv /var/lib/etcd /var/lib/etcd.broken.$(date +%s)`.
3. Restore the same `snapshot.db` on every `roles:etcd` node (substitute `<NAME>`, `<IP>`, and `<INITIAL_CLUSTER>`):

```bash
etcdctl snapshot restore /var/backups/etcd/snapshot.db \
  --data-dir=/var/lib/etcd \
  --name=<NAME> \
  --initial-cluster="<INITIAL_CLUSTER>" \
  --initial-cluster-token="k8s-prod-etcd-cluster" \
  --initial-advertise-peer-urls="https://<IP>:2380"
chown -R etcd:etcd /var/lib/etcd && chmod 0700 /var/lib/etcd
```

4. Start `etcd` on all members (`systemctl start etcd`), confirm `etcdctl endpoint health --cluster` reports every member healthy, then start `kube-apiserver` (`systemctl start kube-apiserver`).

## Troubleshooting

- `preflight` reports `IP not assigned to any interface`: Check that the static IP on the server matches `nodes[].ip`, or set `netiface` explicitly in `inventory/cluster.yaml`.
- `accept-keys` times out waiting for a minion key: Verify `4505-4506/TCP` connectivity to the Salt Master and inspect `/var/log/salt/minion` on the node.
- `kube_proxy_mode: ipvs` reports missing modules: Confirm `ip_vs` kernel modules are available, or set `kube_proxy_mode` to `iptables`.
- A worker cannot reach the control plane: Check `systemctl status kube-apiserver-lb`, `journalctl -u kube-apiserver-lb`, and backend entries in `/etc/haproxy/kube-apiserver-lb.cfg`.
- Orchestration logs live on the Salt Master at `/root/orch-deploy.log`, `/root/orch-upgrade.log`, `/root/orch-rotate-encryption-key.log`, and `/var/log/salt/master`.
