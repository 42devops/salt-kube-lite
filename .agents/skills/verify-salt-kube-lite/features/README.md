# salt-kube-lite verification map

This directory is the maintained source for verifying user-facing behavior of `salt-kube-lite`. Read this index before driving the cluster, then use the matching feature file as the recipe.

## Baseline preconditions

- Create an evidence directory outside the repo: `RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"` and `EVIDENCE_DIR="/tmp/salt-kube-lite-evidence/${RUN_ID}"`.
- Set `VERIFY=".agents/skills/verify-salt-kube-lite/scripts/verify-skl"`.
- Ensure Podman machine is running and no conflicting `salt`, `minion01`, or `minion02` containers exist before launching.
- For cluster features, launch fresh nodes with `"${VERIFY}" launch --evidence-dir "${EVIDENCE_DIR}"` and require `"${VERIFY}" doctor` to report `Doctor result: HEALTHY` and `3/3` Salt ping responses.
- Never drive a cluster instance that was not started by this verification run.

## Driving conventions

- Start every recipe from the baseline state unless its preconditions state that `cluster-bootstrap` (`orch.kubernetes`) must already have succeeded.
- Treat every command as literal. Keep quoted flags, targets, and filenames unchanged.
- Wrap every verification step with `"${VERIFY}" capture "${EVIDENCE_DIR}" <artifact-name> -- <command>` so command, stdout, stderr, and exit code are saved.
- Run node commands through `"${VERIFY}" exec <node> -- <command>`.
- Always run `"${VERIFY}" cleanup` after the run (including after failed runs). Never remove `${EVIDENCE_DIR}` during cleanup.

## Proof and skip reporting

- Capture both the user/operator action and an independent read-only check of the resulting side effect.
- CLI proof includes the literal command, stdout, stderr, and exit code (`*.log` and `*.exit`).
- Mutation proof (such as Secret encryption or workload creation) includes a read-only second view of the stored state (`etcdctl get`, `kubectl get`, `curl`, `openssl x509`).
- Negative security proofs (such as worker Mine denial or signing policy rejection) capture the exact rejection response from the worker node itself.
- Record the feature ID and entry point in every artifact filename.
- Report an unreachable path (for example live `chrony` clock sync or `ip_vs` kernel modules inside a container stand-in) with the attempted command and unmet precondition. Do not claim it verified via the container stand-in.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with verify-skl` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

## Features

- [Static lint and binary checksum verification](./static-lint.md) covers `make download`, `make lint`, 299-template multi-OS/arch rendering, and bare-metal inventory validation.
- [Cluster bootstrap and idempotency](./cluster-bootstrap.md) covers cold `orch.kubernetes` provisioning across 3 nodes and zero-error idempotent re-run convergence.
- [Workload smoke test](./workload-smoke.md) covers CoreDNS readiness, nginx Deployment scheduling, `kubectl exec`/`logs` Webhook RBAC, and NodePort HTTP connectivity.
- [Secret encryption at rest](./secret-encryption.md) covers dynamic CA-generated `aesgcm` Secret encryption verified directly in raw etcd storage.
- [P0 security boundaries](./p0-security-boundaries.md) covers explicit Salt key acceptance, Salt Mine ACL denial to workers, `x509_v2` `kube_master` policy rejection, 1-year leaf cert lifetimes, loopback control-plane bindings, and GA binary versions.
- [P1 HA and network scalability](./p1-ha-and-network.md) covers worker local L4 TCP API Server proxy (`127.0.0.1:16443`), etcd 8 GiB quota/compaction/metrics/defrag, and expanded `10.96.0.0/16` Service CIDR.
- [P2 node protection, observability, and P3 Day-2 operations](./p2-p3-day2-ops.md) covers kubelet resource reservations/eviction/PID limits, chrony NTP & Prometheus scrape/alert rules, live etcd backup/restore drill, `orch.rotate-certs`, `orch.upgrade`, and `pillar/prod/` safety guards.
