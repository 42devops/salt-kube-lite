# salt-kube-lite

SaltStack 3008 automation that provisions and maintains a Kubernetes `v1.32.3` cluster, based on [Kubernetes The Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way).

## Software versions

| Component | Version |
| --- | --- |
| Base OS | Ubuntu 24.04 LTS / Rocky Linux 9 (`amd64` and `arm64`) |
| SaltStack | `3008` LTS (Onedir, Broadcom repo, `x509_v2`) |
| Kubernetes | `v1.32.3` (`dl.k8s.io`) |
| etcd | `v3.5.36` GA (`etcd-io/etcd`) |
| containerd | `v2.2.10` GA (v2 config with `SystemdCgroup = true`) |
| runc | `v1.4.4` GA |
| CNI plugins | `v1.6.2` (`bridge`, `loopback`, and static pod routes) |
| crictl (`cri-tools`) | `v1.32.0` |
| CoreDNS | `v1.11.3` (`registry.k8s.io/coredns/coredns:v1.11.3`) |

The build scripts and pillars support both `amd64` and `arm64`.

## Architecture

### PKI and security

The Salt Master disables `open_mode` and `auto_accept`, so operators accept minion keys explicitly. Salt `x509_v2` enforces three role-scoped signing policies (`kube_master`, `kube_node`, and `kube_proxy`) and issues 365-day leaf certificates. Salt Mine ACLs restrict `ca.key`, `sa.key`, and `encryption.key` to `roles:kube-master` nodes. The CA generates a cluster-unique 32-byte key on first boot, and `kube-apiserver` encrypts Kubernetes Secrets in etcd with `aesgcm` (`EncryptionConfiguration` `apiserver.config.k8s.io/v1`, with multi-key rotation support).

### Control plane and high availability

The control plane runs `kube-apiserver` without `api/all=true` and sets `--apiserver-count` from the number of `roles:kube-master` nodes. Both `kube-controller-manager` and `kube-scheduler` enable leader election and bind to `127.0.0.1` by default. Each worker runs a local Nginx `stream` L4 TCP proxy (`kube-apiserver-lb` on `127.0.0.1:16443`) across all master nodes, or connects to an external load balancer when `lb.mode` is set to `external`. The TLS-secured `etcd` cluster enables periodic auto-compaction, an 8 GiB backend quota, loopback metrics on port `2381`, and a weekly staggered `etcd-defrag.timer`.

### Worker nodes and networking

Workers run `containerd` v2 with the `systemd` cgroup driver, `runc`, and `crictl`. Each `kubelet` uses Webhook authorization, sets `podPidsLimit: 4096`, and configures `kubeReserved`, `systemReserved`, and `evictionHard`. The cluster uses the `10.96.0.0/16` Service CIDR (`10.96.0.1` for `kubernetes`, `10.96.0.10` for CoreDNS) and supports `iptables` or `ipvs` (`strictARP: true`) in `kube-proxy`. Networking defaults to CNI `bridge` with persistent inter-node Pod CIDR routes, and supports switching `cni.plugin` to Cilium `1.16.5` with optional `kubeProxyReplacement`. CoreDNS `v1.11.3` deploys with `discovery.k8s.io/endpointslices` RBAC and a rollout readiness check.

### Observability and Day-2 operations

Salt configures `chrony` NTP on all nodes, renders a role-aware `/etc/motd` dashboard from Grains, Pillar, and Salt Mine, and syncs the `sklite` module (`sklite.health`, `sklite.certs`, `sklite.summary`) for cluster audits. Control-plane nodes render Prometheus scrape configs and 7 alerting rules under `/etc/kubernetes/monitoring/`. A daily `etcd-backup.timer` saves and verifies snapshots, and `/usr/local/bin/etcd-restore-verify.sh` tests restoration into a temporary directory. Day-2 orchestration states handle rolling upgrades (`orch.upgrade`), certificate rotation (`orch.rotate-certs`), worker scale-out (`orch.add-node`), and safe node removal (`orch.remove-node`). Production overrides live in `pillar/prod/`.

## Quickstart

### Bare-metal production deployment (zero to production)

See [docs/BAREMETAL_DEPLOYMENT.md](./docs/BAREMETAL_DEPLOYMENT.md) for the complete bare-metal guide, firewall port matrix, air-gapped offline installation, and disaster recovery runbook.

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# Edit IPs, SSH settings, VIP, and roles in inventory/cluster.yaml, then run:
make deploy INVENTORY=inventory/cluster.yaml
```

### Local 3-node lab (Docker or Podman)

The local lab replaces Vagrant with three systemd + SSH containers (`lab-salt`, `lab-worker01`, `lab-worker02`) driven by the same `scripts/deploy-baremetal.sh` CLI used on real servers. It auto-detects Docker (Docker Desktop, OrbStack, Colima, Lima, Linux Docker) or Podman (Podman Machine, Linux Podman), and supports both `LAB_OS=ubuntu24` (default) and `LAB_OS=rocky9`.

```bash
# Start 3 fresh systemd + SSH nodes and deploy the full cluster
make lab-up
make lab-deploy

# Open an interactive SSH shell on the control plane (shows /etc/motd)
make lab-ssh
# Or on a worker: make lab-ssh NODE=lab-worker01

# Inspect cluster health, certificates, and nodes from the host
make lab-status
make lab-health
make lab-certs

# Tear down the local lab cleanly
make lab-down
```

To run the entire zero-to-production deployment, mTLS kubeconfig verification, MOTD and `sklite` checks, etcd backup drill, forced certificate rotation, and automatic cleanup in one command:

```bash
make lab-e2e
# Test Rocky Linux 9, 4th-node scale-out/in + encryption key rotation, or 3-master HA failover:
LAB_OS=rocky9 make lab-e2e
make lab-scale
make lab-ha-failover
ENGINE=docker make lab-e2e
```

Component versions and SHA256 checksums live in [versions.yaml](./versions.yaml). Run `uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch` to fetch official `amd64`/`arm64` checksums and sync `Makefile`, `scripts/download.sh`, and `pillar/local/*` atomically.

If you need separate Linux kernels locally (to test `ip_vs` modules or a live `chrony` daemon), boot three Ubuntu 24.04 or Rocky 9 VMs with [Lima](https://lima-vm.io/) or [Multipass](https://multipass.run/), put their IPs in `inventory/cluster.yaml`, and run `make deploy INVENTORY=inventory/cluster.yaml`.

### Static lint and deep P0-P3 security verification

```bash
# Static syntax checks, 299-template multi-OS/arch render tests, and bare-metal inventory tests
make lint

# Full 3-node Podman P0/P1/P2/P3 deep-assertion suite
make download
make e2e
make e2e-down
```

### Day-2 maintenance commands

```bash
# Dry-run preview before applying changes
make deploy-plan INVENTORY=inventory/cluster.yaml

# Cluster-wide service health and X.509 certificate expiry audit
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml

# Take an etcd snapshot and run a non-destructive restore drill
make deploy-backup INVENTORY=inventory/cluster.yaml

# Renew expiring leaf certificates (pass --force via deploy-baremetal.sh to rotate early)
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# Rolling upgrade: backup etcd, upgrade etcd and control plane, drain and upgrade workers serially, update addons
make deploy-upgrade INVENTORY=inventory/cluster.yaml

# Scale out a worker or drain and remove a node
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

During bare-metal or lab bootstrap, `scripts/deploy-baremetal.sh` detects each node's private network interface by IP and writes it to the `netiface` grain, with `hw:netiface` in `pillar/local/common/init.sls` as the fallback. Edit `pillar/local/common/packages_ubuntu.sls` to change OS packages and `inventory/cluster.yaml` (rendered via `make render-inventory`) to change cluster parameters.

## References

- https://github.com/kelseyhightower/kubernetes-the-hard-way
- https://github.com/BadgerOps/salt-workspace
- https://github.com/mitodl/salt-ops
- https://github.com/kubic-project/salt
