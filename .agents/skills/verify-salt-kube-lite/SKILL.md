---
name: verify-salt-kube-lite
description: >-
  End-to-end verification skill for salt-kube-lite (SaltStack 3008 and Kubernetes v1.32.3
  cluster provisioning via Makefile and Salt orchestration). Use whenever verifying changes to
  Salt formulas, pillars, orchestration states, PKI policies, binary versions,
  or cluster runtime behavior on a 3-node systemd cluster.
---

# Verify `salt-kube-lite`

Use this skill to verify `salt-kube-lite` end to end. It builds `./dist`, boots three Ubuntu 24.04 systemd containers (`salt`, `minion01`, and `minion02`) in Podman, runs `salt-run state.orchestrate orch.kubernetes`, exercises workloads and security boundaries, saves proof logs, and removes the test containers.

Operators drive this repository through Makefile targets (`make download`, `make all`, `make lint`, `make lab-e2e`, `make e2e`, and `make deploy`) along with `kubectl`, `etcdctl`, and node `systemd` units.

## Isolation constraint

Do not run two instances on the same Podman machine. The cluster uses fixed container names (`salt`, `minion01`, `minion02`), a fixed network (`skl-net`), and a fixed subnet (`172.16.10.0/24`, matching `pillar/local/salt/mine.sls`).

`verify-skl launch` checks for existing `salt`, `minion01`, or `minion02` containers and exits with an error if any exist. Run `verify-skl doctor` to inspect an active cluster, or run `verify-skl cleanup` before starting a new run.

## Helper script

The executable helper script wraps all verification commands.

```bash
VERIFY=".agents/skills/verify-salt-kube-lite/scripts/verify-skl"
```

Subcommands:

- `${VERIFY} doctor` performs a read-only check of Podman, the three containers, systemd, Salt 3008, the `/srv` mount, and Kubernetes status.
- `${VERIFY} launch [--evidence-dir DIR]` runs `make download`, runs `make all`, boots `salt`, `minion01`, and `minion02`, accepts only their three Salt keys (`auto_accept: False`), applies `salt.master` and `salt.minion`, waits for each node's `salt-minion` `MainPID` to change, and verifies `salt '*' test.ping`.
- `${VERIFY} exec <node> -- <cmd...>` runs `<cmd...>` inside `salt`, `minion01`, or `minion02`.
- `${VERIFY} capture <evidence-dir> <name> -- <cmd...>` runs `<cmd...>`, writes `<evidence-dir>/<name>.log` (command, stdout, stderr, and exit code) and `<evidence-dir>/<name>.exit`, and returns the command's exit code.
- `${VERIFY} cleanup` deletes only `salt`, `minion01`, `minion02`, volumes `skl-*-containerd`, and network `skl-net`. It never kills host processes by name and never deletes `<evidence-dir>`.

## Launch

1. Create a run ID and an evidence directory outside the repository so cleanup does not remove proof files.

```bash
RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
EVIDENCE_DIR="/tmp/salt-kube-lite-evidence/${RUN_ID}"
mkdir -p "${EVIDENCE_DIR}"
VERIFY=".agents/skills/verify-salt-kube-lite/scripts/verify-skl"
```

2. Run static validation first. `make lint` takes about 3 seconds and checks Python syntax, shell syntax, static YAML, forbidden patterns, 299 Jinja and SLS templates across three OS/arch profiles plus cold empty-mine bootstrap, and bare-metal inventory validation.

```bash
"${VERIFY}" capture "${EVIDENCE_DIR}" 00-lint -- make lint
```

3. Launch three fresh nodes from empty container and volume state.

```bash
"${VERIFY}" launch --evidence-dir "${EVIDENCE_DIR}"
```

`launch` and `doctor` verify these ready conditions:

- The Podman machine is reachable and `skl-net` (`172.16.10.0/24`) exists.
- `salt` (`172.16.10.10`), `minion01` (`172.16.10.21`), and `minion02` (`172.16.10.22`) report `systemctl is-system-running` as `running` or `degraded`.
- `salt-key -l acc` contains only `salt`, `minion01`, and `minion02`.
- `salt.master` and `salt.minion` have converged and each node's `salt-minion` `MainPID` has restarted.
- `salt '*' test.ping` returns `True` for all three nodes.

`launch` stops once Salt is ready. To provision Kubernetes itself, drive the `cluster-bootstrap` feature (`./tests/e2e/run.sh orch`).

## Doctor

Run this read-only check before driving a feature or whenever something fails.

```bash
"${VERIFY}" doctor
```

`doctor` prints current state without modifying the cluster:

- Podman version and machine reachability.
- Status of `skl-net`, `salt`, `minion01`, and `minion02`.
- Salt version, accepted keys, and `salt -t 5 '*' test.ping` count.
- Presence of `/srv/salt/local/orch/kubernetes.sls`.
- `kubectl get nodes -o wide` when `/var/lib/kubernetes/admin.kubeconfig` exists.

## Drive

Read the feature map index at [features/README.md](./features/README.md) first, then follow the matching feature file:

- [features/static-lint.md](./features/static-lint.md) covers binary SHA256 verification, 299-template multi-OS/arch rendering, and bare-metal inventory validation.
- [features/cluster-bootstrap.md](./features/cluster-bootstrap.md) covers cold `orch.kubernetes` provisioning and idempotent re-run convergence.
- [features/workload-smoke.md](./features/workload-smoke.md) covers CoreDNS, nginx Deployment scheduling, `kubectl exec` and `logs` Webhook RBAC, and NodePort HTTP reachability.
- [features/secret-encryption.md](./features/secret-encryption.md) covers dynamic CA-generated `aesgcm` Secret encryption verified in raw etcd storage.
- [features/p0-security-boundaries.md](./features/p0-security-boundaries.md) covers Salt Mine private-key ACL denial, `x509_v2` `kube_master` policy rejection for workers, 365-day leaf certificates, loopback control-plane bindings, and GA binaries.
- [features/p1-ha-and-network.md](./features/p1-ha-and-network.md) covers the worker local L4 TCP proxy (`127.0.0.1:16443`), etcd 8 GiB quota, compaction, metrics, live defrag, and the `10.96.0.0/16` Service CIDR.
- [features/p2-p3-day2-ops.md](./features/p2-p3-day2-ops.md) covers kubelet reservations, eviction thresholds, PID limits, chrony and monitoring configs, live etcd backup and restore drills, `orch.rotate-certs`, `orch.upgrade`, and `pillar/prod/` guards.

Always drive through the operator CLI (`make`, `tests/e2e/run.sh`, `salt-run`, `kubectl`, `etcdctl`, and `salt-call`). Never edit internal state files to force a check to pass.

## Evidence

Store all proof artifacts under `/tmp/salt-kube-lite-evidence/${RUN_ID}/`, outside the Git repository and container volumes.

Proof rules:

- Record the exact command, stdout, stderr, and exit code for every step with `verify-skl capture`.
- Capture both the action (`kubectl create secret`, `salt-run state.orchestrate`) and an independent read-only verification of its side effect (`etcdctl get`, `kubectl get`, `openssl x509`, or a worker `salt-call mine.get` returning `{}`).
- Do not treat `test=True` dry-runs as proof of runtime behavior. If you run a dry-run, verify what it actually skipped or modified.
- Name each artifact after its feature ID and entry point (for example `p0-security-boundaries-mine-acl.log`).

## Cleanup

Tear down the containers after every run, including failed runs, so containers, volumes, and `skl-net` do not stay behind.

```bash
"${VERIFY}" cleanup
```

Confirm teardown and verify that proof artifacts remain on disk.

```bash
"${VERIFY}" doctor || true
ls -la "${EVIDENCE_DIR}"
```

`cleanup` runs `tests/e2e/run.sh down`, which removes only `salt`, `minion01`, `minion02`, volumes `skl-*-containerd`, and network `skl-net`. It does not touch `/tmp/salt-kube-lite-evidence/`.

## Stand-in differences (Podman/Docker containers vs. physical bare-metal servers)

This skill uses privileged Podman or Docker systemd containers (`lab/Containerfile.ubuntu24`) as a fast local stand-in for physical Linux servers. For SSH-driven bare-metal simulation (empty `/srv`, `sudo rsync`, and `scripts/deploy-baremetal.sh`), use `make lab-e2e` (`scripts/lab.sh`, supporting both Docker and Podman). The four container stand-in differences below remain unverified until tested on physical hosts or full Linux VMs (such as Lima or Multipass):

1. `Containerfile` pre-installs base packages and Salt 3008 at image build time. On bare-metal servers, `scripts/deploy-baremetal.sh bootstrap` installs Salt 3008 and `formulas/packages` installs packages live.
2. Container harnesses unmount the single-file `/etc/hosts` bind-mount so Salt `file.blockreplace` does not hit `EBUSY`. Bare-metal Linux hosts already have a writable `/etc/hosts`.
3. Kernel modules (`overlay`, `br_netfilter`, and `ip_vs`) load inside the host or Podman/Docker Linux VM rather than inside each container. Bare-metal servers load kernel modules directly.
4. `formulas/chrony/init.sls` skips installing and starting the `chrony` daemon inside containers and only writes `/etc/chrony/chrony.conf` because containers share the host clock. Bare-metal servers install and run `chrony` or `chronyd`.
