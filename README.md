# salt-kube-lite

English | [简体中文](./README.zh-CN.md)

SaltStack 3008 automation that provisions and maintains a Kubernetes `v1.32.3` cluster, modeled on [Kubernetes The Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way).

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
| Local API proxy | HAProxy `2.8` LTS (`kube-apiserver-lb.service`) |

All scripts, manifests, and pillars support `amd64` and `arm64`. Component versions and SHA256 checksums live in [versions.yaml](./versions.yaml).

## Directory layout

```text
salt-kube-lite/
├── Makefile                  # Unified CLI entrypoints (deploy, lab, lint, package)
├── versions.yaml             # Single source of truth for component versions and SHA256s
├── docs/                     # Bare-metal deployment and Day-2 guides (EN / ZH)
├── inventory/                # Cluster inventory templates (3-node converged and 6-node HA)
├── salt/                     # All SaltStack configuration
│   ├── states/               # Top file, role definitions, and Day-0/Day-2 orchestrations
│   ├── formulas/             # Component formulas (etcd, kube-*, containerd, salt, haproxy)
│   ├── pillar/               # Default (local/) and production override (prod/) pillars
│   ├── reactor/              # Salt Master event reactors
│   ├── _grains/              # Custom Salt grains
│   ├── _macros/              # Reusable Jinja macros (certs, kubectl)
│   ├── _modules/             # Custom execution modules (sklite, caasp_*)
│   └── _states/              # Custom state modules (caasp_cmd, caasp_retriable)
├── scripts/                  # Production bare-metal and build automation CLI
├── lab/                      # Self-contained Docker/Podman systemd + SSH lab (lab.sh, Containerfile.*)
└── tests/                    # Static lint, 302-template render tests, pipeline, and E2E suite
```

## Architecture

### PKI and security

The Salt Master disables `open_mode` and `auto_accept`, so operators accept minion keys explicitly. Salt `x509_v2` enforces three role-scoped signing policies (`kube_master`, `kube_node`, and `kube_proxy`) and issues 365-day leaf certificates (2048-bit RSA by default, configurable via pillar; 4096-bit RSA root CA). Salt Mine ACLs restrict `ca.key`, `sa.key`, and `encryption.key` to `roles:kube-master` nodes. On first boot, the CA generates a cluster-unique 32-byte key, and `kube-apiserver` encrypts Secrets in etcd with `aesgcm` (`EncryptionConfiguration` `apiserver.config.k8s.io/v1`) with multi-key online rotation support. All control-plane and kubelet listeners enforce TLS 1.2 or higher (`VersionTLS12`).

### Control plane and high availability

`kube-apiserver` runs without `api/all=true`, sets `--apiserver-count` from the count of `roles:kube-master` nodes, and caps inflight traffic (`--max-requests-inflight=400`, `--max-mutating-requests-inflight=200`). `kube-controller-manager` and `kube-scheduler` enable leader election and bind to `127.0.0.1` by default. Each worker runs a local HAProxy L4 TCP proxy (`kube-apiserver-lb` on `127.0.0.1:16443`) with active TCP health checks (`inter 3s fall 2 rise 2`) and immediate session teardown (`on-marked-down shutdown-sessions`) across all masters, or connects to an external VIP when `lb.mode` is `external`. The TLS-secured `etcd` cluster enables periodic auto-compaction, an 8 GiB backend quota, loopback metrics on port `2381`, best-effort I/O priority, and a weekly staggered `etcd-defrag.timer`.

### Worker nodes, kernel tuning, and networking

All critical daemons (`etcd`, `kube-apiserver`, `kube-controller-manager`, `kube-scheduler`, `containerd`, `kubelet`, `kube-proxy`) run with `OOMScoreAdjust=-999`, `Restart=always`, and raised file descriptor limits (`LimitNOFILE=1048576` on data-plane and storage units). HAProxy runs with `OOMScoreAdjust=-998`. Salt applies Kubernetes sysctl limits (`fs.file-max`, `fs.inotify.max_user_instances`, `fs.inotify.max_user_watches`, `vm.max_map_count`, `net.core.somaxconn`, `net.ipv4.tcp_max_syn_backlog`, and `net.netfilter.nf_conntrack_max`) only where `/proc/sys` is writable.

Each `kubelet` enforces Webhook authorization, `podPidsLimit: 4096`, `kubeReserved`, `systemReserved`, soft and hard eviction thresholds, and graceful node shutdown (`shutdownGracePeriod: 30s`, `shutdownGracePeriodCriticalPods: 10s`). The cluster uses `10.96.0.0/16` for Services (`10.96.0.1` for `kubernetes`, `10.96.0.10` for CoreDNS) and supports `iptables` or `ipvs` (`strictARP: true`) in `kube-proxy`. Networking defaults to CNI `bridge` with persistent inter-node Pod CIDR routes, and supports switching `cni.plugin` to Cilium `1.16.5` with optional `kubeProxyReplacement`. CoreDNS `v1.11.3` deploys with `endpointslices` RBAC, hostname `podAntiAffinity`, and a `PodDisruptionBudget` (`minAvailable: 1`).

### Salt operations and Day-2 lifecycle

The Salt Master caps job cache retention (`keep_jobs: 48`), bounds CLI gather wait (`gather_job_timeout: 15`), runs `worker_threads: 5`, and fires `orch.update-etc-hosts` only on real membership changes (`salt/presence/change` with non-empty `new` or `lost`). Minions use reconnect backoff (`random_reauth_delay: 15`, `master_alive_interval: 30`), jittered schedules (`splay: 60` for Mine and grains, daily `sklite.certs`), and disable implicit `startup_states`.

Salt renders a role-aware `/etc/motd` dashboard from Grains, Pillar, and Salt Mine, and syncs the `sklite` execution module:

- `sklite.health` checks systemd units, swap, `br_netfilter`, root and etcd disk usage, and live L4/L7 probes (`etcd /health`, `kube-apiserver /livez`, `kube-controller-manager` and `kube-scheduler /healthz`, `kubelet /healthz`, `containerd.sock`, and local HAProxy TCP port `16443`).
- `sklite.certs` audits all certificates under `/etc/pki/*.crt` plus the CA anchor and reports `min_days_left`.
- `sklite.drift` compares running binary versions against Pillar targets and detects stuck orchestration grains.
- `sklite.summary` prints node hardware, role, OS, and version metadata.

Control-plane nodes render Prometheus scrape configs and 7 alerting rules under `/etc/kubernetes/monitoring/`. A daily `etcd-backup.timer` saves and verifies snapshots (failing loudly if `backup_s3_uri` is set without the `aws` CLI), and `/usr/local/bin/etcd-restore-verify.sh` verifies restoration into a temporary directory. Day-2 orchestrations run an etcd health gate before modifying any node and handle rolling upgrades with per-member Raft verification (`orch.upgrade`), certificate rotation (`orch.rotate-certs`), online Secret encryption key rotation (`orch.rotate-encryption-key`), worker scale-out (`orch.add-node`), and node removal (`orch.remove-node`). Production overrides live in [salt/pillar/prod/README.md](./salt/pillar/prod/README.md).

## Quickstart

### Bare-metal production deployment

Read [docs/BAREMETAL_DEPLOYMENT.md](./docs/BAREMETAL_DEPLOYMENT.md) for the full deployment guide, firewall port matrix, air-gapped installation steps, and disaster recovery runbook.

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
# Edit IPs, SSH settings, VIP, and roles in inventory/cluster.yaml, then run:
make deploy INVENTORY=inventory/cluster.yaml
```

### Local lab (Docker or Podman)

The local lab starts systemd and SSH containers driven by the same `scripts/deploy-baremetal.sh` CLI used on physical servers. It detects Docker or Podman automatically, starts nodes in parallel, caches CoreDNS, `nginx:1.27-alpine`, and `pause:3.10` OCI images in `.cache/lab-images/`, and mounts `./dist` read-only to `/srv` by default (`LAB_FAST_SYNC=1`; pass `LAB_FAST_SYNC=0` to exercise SSH `rsync`). Both `LAB_OS=ubuntu24` (default) and `LAB_OS=rocky9` are supported.

```bash
# Start 3 fresh systemd + SSH nodes and deploy the full cluster
make lab-up
make lab-deploy

# Open an interactive SSH shell on the control plane (shows /etc/motd)
make lab-ssh
# Or on a worker: make lab-ssh NODE=lab-worker01

# Inspect cluster health, certificates, version drift, and nodes
make lab-status
make lab-health
make lab-certs
make lab-drift

# Tear down the local lab cleanly
make lab-down
```

Run end-to-end verification suites with automatic teardown:

```bash
# Full 3-node deploy, mTLS kubeconfig, MOTD, sklite health/certs/drift, etcd backup, and forced cert rotation
make lab-e2e
LAB_OS=rocky9 make lab-e2e

# Online aesgcm Secret encryption key rotation + live 4th-node add-node and remove-node
make lab-scale

# 4-node 3-master HA deploy + live master01 outage and worker HAProxy failover
make lab-ha-failover

# Force Docker explicitly
ENGINE=docker make lab-e2e
```

If you need separate Linux kernels locally (to test `ip_vs` modules or a live `chrony` daemon), boot three Ubuntu 24.04 or Rocky 9 VMs with [Lima](https://lima-vm.io/) or [Multipass](https://multipass.run/), put their IPs in `inventory/cluster.yaml`, and run `make deploy INVENTORY=inventory/cluster.yaml`.

### Component version bumps

Update component versions and official `amd64`/`arm64` SHA256 checksums atomically across `versions.yaml`, `Makefile`, `scripts/download.sh`, and `salt/pillar/local/*`:

```bash
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

### Static lint and deep security verification

```bash
# Single-process AST, static YAML, versions.yaml, 302-template render tests, and inventory pipeline checks
make lint

# Legacy P0-P3 Podman/Docker deep-assertion suite
make download
make e2e
make e2e-down
```

### Day-2 maintenance commands

```bash
# Dry-run preview before applying changes
make deploy-plan INVENTORY=inventory/cluster.yaml

# Cluster-wide functional health, X.509 expiry audit, and version drift check
make deploy-health INVENTORY=inventory/cluster.yaml
make deploy-certs INVENTORY=inventory/cluster.yaml
make deploy-drift INVENTORY=inventory/cluster.yaml

# Take an etcd snapshot and run a non-destructive restore drill
make deploy-backup INVENTORY=inventory/cluster.yaml

# Renew expiring leaf certificates (pass --force via deploy-baremetal.sh to rotate early)
make deploy-rotate-certs INVENTORY=inventory/cluster.yaml

# Online zero-downtime aesgcm Secret encryption key rotation
make deploy-rotate-encryption-key INVENTORY=inventory/cluster.yaml

# Rolling upgrade: verify quorum, backup etcd, upgrade etcd per member, upgrade masters, drain and upgrade workers, update addons
make deploy-upgrade INVENTORY=inventory/cluster.yaml

# Scale out a worker or drain and remove a node
make deploy-add-node INVENTORY=inventory/cluster.yaml NODE=worker03
make deploy-remove-node INVENTORY=inventory/cluster.yaml NODE=worker02
```

During bootstrap, `scripts/deploy-baremetal.sh` detects each node's private network interface by IP and writes it to the `netiface` grain, with `hw:netiface` in `salt/pillar/local/common/init.sls` as the fallback. Edit `salt/pillar/local/common/packages_ubuntu.sls` or `salt/pillar/local/common/packages_centos.sls` to change OS packages, and edit `inventory/cluster.yaml` (rendered via `make render-inventory`) to change cluster parameters.

## References

- https://github.com/kelseyhightower/kubernetes-the-hard-way
- https://github.com/BadgerOps/salt-workspace
- https://github.com/mitodl/salt-ops
- https://github.com/kubic-project/salt
