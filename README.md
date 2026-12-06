# salt-kube-lite

English | [简体中文](./README.zh-CN.md)

SaltStack 3008 automation that provisions and maintains a Kubernetes `v1.32.3` cluster, modeled on [Kubernetes The Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way).

## Software versions

| Component | Version |
| --- | --- |
| Base OS | Ubuntu 24.04 LTS / Rocky Linux 9 (`amd64`, `arm64`) |
| SaltStack | `3008` LTS (Onedir, Broadcom repo, `x509_v2`) |
| Kubernetes | `v1.32.3` (`dl.k8s.io`) |
| etcd | `v3.5.36` GA |
| containerd / runc / crictl | `v2.2.10` / `v1.4.4` / `v1.32.0` |
| CNI plugins / CoreDNS | `v1.6.2` / `v1.11.3` |
| Local API proxy | HAProxy `2.8` LTS (`kube-apiserver-lb.service`) |

All component versions and `amd64`/`arm64` SHA256 checksums live in [versions.yaml](./versions.yaml) and are consumed directly by `Makefile` and `scripts/download.sh`.

## Directory layout

```text
salt-kube-lite/
├── Makefile                  # Unified CLI entrypoints (deploy, lab, lint, package)
├── versions.yaml             # Single source of truth for versions and SHA256s
├── docs/                     # Bare-metal deployment and Day-2 guides (EN / ZH)
├── inventory/                # Cluster inventory templates (3-node and 6-node HA)
├── salt/                     # Salt states, formulas, pillars, reactor, macros, and sklite module
│   ├── states/               # Top file, roles, and Day-0/Day-2 orchestrations
│   ├── formulas/             # Single-file component formulas (etcd, kube-*, containerd, haproxy, salt)
│   ├── pillar/               # Default (local/) and production override (prod/) pillars
│   ├── reactor/              # Salt Master event reactors
│   ├── _macros/              # Reusable Jinja macros (certs, kubectl, kube_binary, etcd_health_gate)
│   └── _modules/             # Custom Salt module (sklite)
├── scripts/                  # Bare-metal SSH CLI, downloader, inventory renderer, offline bundler
├── lab/                      # Docker/Podman systemd + SSH lab (lab.sh, Containerfile.*)
└── tests/                    # Static lint, auto-discovered template render tests, and pipeline tests
```

## Architecture

- **PKI and security**: `open_mode: False`, `auto_accept: False`, Salt `x509_v2` role-scoped signing policies (`kube_master`, `kube_node`, `kube_proxy`), 365-day 2048-bit RSA leaf certs, 4096-bit root CA, Mine ACLs restricting private keys to `roles:kube-master`, `aesgcm` Secret encryption in etcd with online multi-key rotation, and `VersionTLS12` across all control-plane and kubelet listeners.
- **Control plane and HA**: `kube-apiserver` sets `--apiserver-count` dynamically and caps inflight requests (`400`/`200`). `kube-controller-manager` and `kube-scheduler` bind to `127.0.0.1` with leader election. Workers run local HAProxy (`127.0.0.1:16443`) with active `option tcp-check` and `on-marked-down shutdown-sessions` (or connect to an external VIP when `lb_mode: external`). `etcd` enforces an 8 GiB quota, auto-compaction, loopback metrics (`2381`), daily `etcd-backup.timer`, `etcd-restore-verify.sh`, and weekly `etcd-defrag.timer`.
- **Workers and networking**: Critical daemons run with `OOMScoreAdjust=-999` and `LimitNOFILE=1048576`. `kubelet` uses Webhook authz, `podPidsLimit: 4096`, resource reservations, soft/hard eviction, and graceful shutdown. Networking supports CNI `bridge` with persistent pod routes or Cilium `1.16.5` (optional `kubeProxyReplacement`), `iptables` or `ipvs` (`strictARP: true`), and CoreDNS `v1.11.3` with `PodDisruptionBudget` and `podAntiAffinity`.
- **Salt SRE and continuous enforcement**: Master uses `keep_jobs: 48`, `gather_job_timeout: 15`, `worker_threads: 5`, and presence-only `orch.update-etc-hosts`. Minions sync `sklite` (`sklite.health`, `sklite.certs`, `sklite.drift`, `sklite.enforce`, `sklite.summary`), render `/etc/motd`, and run guarded three-tier continuous enforcement: hourly safe-tier self-healing (`sysctl`, `etc-hosts`, `chrony`, `motd`, `swap.disable`, skipped automatically whenever `*_in_progress` orchestration locks are set), 4-hour read-only full config drift audits (`state.highstate test=True`), and Master-driven serialized full enforcement (`orch.enforce`, etcd health gate + `batch: 1`). Production overrides are rendered from `inventory/cluster.yaml` into `salt/pillar/<env>/`.

## Quickstart

### Bare-metal deployment

See [docs/BAREMETAL_DEPLOYMENT.md](./docs/BAREMETAL_DEPLOYMENT.md) for prerequisites, port matrix, air-gapped installation, and disaster recovery.

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
make deploy INVENTORY=inventory/cluster.yaml
```

### Local lab (Docker or Podman)

```bash
# Interactive 3-node lab (LAB_OS=ubuntu24|rocky9, ENGINE=auto|docker|podman)
make lab-up && make lab-deploy
make lab-ssh                     # Or: make lab-ssh NODE=lab-worker01
make lab-health && make lab-certs && make lab-drift
make lab-down

# Automated end-to-end suites (with automatic teardown)
make lab-e2e                     # Full 3-node deploy, smoke test, sklite, backup, forced cert rotation
LAB_OS=rocky9 make lab-e2e       # Same suite on Rocky Linux 9
make lab-scale                   # Online aesgcm key rotation + live 4th-node add-node/remove-node
make lab-ha-failover             # 4-node 3-master HA deploy + primary apiserver failover drill
```

### Static lint and version bumps

```bash
make lint
uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch
```

### Day-2 operations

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

## References

- https://github.com/kelseyhightower/kubernetes-the-hard-way
- https://github.com/BadgerOps/salt-workspace
- https://github.com/mitodl/salt-ops
- https://github.com/kubic-project/salt
