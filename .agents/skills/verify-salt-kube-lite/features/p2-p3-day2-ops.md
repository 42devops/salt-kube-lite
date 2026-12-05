# P2 node protection, observability, and P3 Day-2 operations

P2 and P3 verification proves that worker kubelets enforce resource reservations, hard eviction thresholds, and PID limits, that chrony NTP and Prometheus scrape/alert configs are rendered cleanly, and that live Day-2 maintenance workflows (etcd snapshot backup + restore drill, rolling certificate rotation `orch.rotate-certs`, and rolling cluster upgrade `orch.upgrade` with worker cordon/drain/uncordon) execute with zero failures.

## Sub-features

- `p2-kubelet-protection` renders and activates `kubeReserved`, `systemReserved`, `evictionHard`, `podPidsLimit: 4096`, and image GC thresholds in `/var/lib/kubelet/kubelet-config.yaml`.
- `p2-chrony-and-monitoring` renders `/etc/chrony/chrony.conf` across all nodes and valid Prometheus scrape/alert YAML under `/etc/kubernetes/monitoring/` on control-plane nodes.
- `p3-etcd-backup-restore` enables `etcd-backup.timer`, saves a verified snapshot via `etcd-backup.service`, and restores it cleanly into an isolated temp dir via `/usr/local/bin/etcd-restore-verify.sh`.
- `p3-rotate-certs` executes `salt-run state.orchestrate orch.rotate-certs saltenv=local` with `Failed: 0` and healthy post-rotation nodes/CoreDNS.
- `p3-rolling-upgrade` executes `salt-run state.orchestrate orch.upgrade saltenv=local` (pre-upgrade etcd backup, rolling etcd, rolling control plane, serial worker cordon/drain/upgrade/uncordon, addons) with `Failed: 0`.
- `p3-prod-env-build` verifies `make all env=prod` layers `pillar/local/` under `pillar/prod/` cleanly and `tests/test_baremetal_pipeline.py` rejects invalid inventories.

## How to get to it (user POV)

- Podman stand-in: run `make e2e-smoke` (or `./tests/e2e/run.sh smoke`), which executes both `[P2 Node Protection & Observability Verification]` and `[P3 Day-2 Operations Verification]`.
- Bare-metal / local lab CLI: run `make deploy-plan`, `make deploy-health`, `make deploy-certs`, `make deploy-backup`, `make deploy-rotate-certs`, `make deploy-upgrade`, `make deploy-add-node`, `make deploy-remove-node` (or `make lab-day2` on the local Docker/Podman lab).

## Driving it with verify-skl

Preconditions:

- Cluster bootstrap (`orch.kubernetes`) has completed and `"${VERIFY}" doctor` reports `Doctor result: HEALTHY`.

- **Verify P2 kubelet protection and configs.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p2-kubelet-monitoring -- bash -c "./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec minion01 -- grep -q 'podPidsLimit: 4096' /var/lib/kubelet/kubelet-config.yaml && ./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec salt -- test -f /etc/chrony/chrony.conf && ./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec salt -- test -f /etc/kubernetes/monitoring/k8s-alerts.yaml && echo PASS: P2 configs present"`. Exit code `0` and stdout reads `PASS: P2 configs present`.
- **Verify P3 etcd backup and restore drill.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p3-etcd-backup-restore -- "${VERIFY}" exec salt -- bash -c "systemctl is-enabled --quiet etcd-backup.timer && systemctl start etcd-backup.service && /usr/local/bin/etcd-restore-verify.sh"`. Exit code `0` and stdout ends with `PASS: etcd snapshot restore verified`.
- **Verify P3 certificate rotation orchestration.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p3-orch-rotate-certs -- "${VERIFY}" exec salt -- salt-run state.orchestrate orch.rotate-certs saltenv=local --state-output=changes`. Exit code `0` and summary reports `Failed: 0`.
- **Verify P3 rolling upgrade orchestration.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p3-orch-upgrade -- "${VERIFY}" exec salt -- salt-run state.orchestrate orch.upgrade saltenv=local --state-output=changes`. Exit code `0`, summary reports `Failed: 0`, and all workers return `Ready` and uncordoned.
- **Verify `env=prod` layered build and inventory validation.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p3-prod-env-build -- uv run --with pyyaml tests/test_baremetal_pipeline.py --fast`. Exit code `0` and stdout ends with `ALL BAREMETAL PIPELINE TESTS PASSED!`.
- **Proof.** All five `.exit` files equal `0` and transcripts prove live snapshot restore, cert rotation, rolling cordon/drain/uncordon upgrade, and prod inventory/build validation.

## Gotchas

- Inside Podman containers, `formulas/chrony/init.sls` renders `/etc/chrony/chrony.conf` but intentionally skips installing/starting the `chrony` clock daemon because containers share the host kernel clock. Live `chronyd` synchronization stays unverified until run on a real VM.
- `orch.add-node` and `orch.remove-node` require `pillar='{"node": "<minion-id>"}'` and refuse to run without it; live 4th-node join and node removal are validated statically via `tests/render_test.py` and require a 4-node topology to exercise live scale-out/in.
- `orch.upgrade` drains each worker serially (`--ignore-daemonsets --delete-emptydir-data --force`); ensure `PodDisruptionBudget` objects exist for critical workloads before running on production clusters.
