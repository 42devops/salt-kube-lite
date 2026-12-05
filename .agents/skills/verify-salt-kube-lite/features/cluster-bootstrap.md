# Cluster bootstrap and idempotency

Cluster bootstrap provisions a working 3-node Kubernetes `v1.32.3` cluster (`salt` control plane + etcd, `minion01` and `minion02` workers + etcd) via `orch.kubernetes` and converges cleanly with zero failures on a second idempotent orchestration run.

## Sub-features

- `bootstrap-up` boots 3 systemd nodes, explicitly accepts their 3 Salt keys (`auto_accept: False`), converges `salt.master` and `salt.minion`, and confirms `salt '*' test.ping`.
- `bootstrap-orch-cold` runs `salt-run state.orchestrate orch.kubernetes saltenv=local` across all 15 orchestration stages with `Failed: 0`.
- `bootstrap-nodes-ready` brings both workers (`minion01`, `minion02`) to `Ready` status on `v1.32.3` and CoreDNS to `2/2` Running.
- `bootstrap-idempotent` re-runs `orch.kubernetes` on the live cluster with `Succeeded: 15`, `Failed: 0`, and no service disruption.

## How to get to it (user POV)

- Podman stand-in: run `make e2e-up` then `make e2e-orch` (or `make e2e` for up + orch + smoke).
- Local lab target: run `make lab-up && make lab-deploy` (Docker or Podman).
- Manual on `salt` node: run `sudo salt-run state.orchestrate orch.kubernetes saltenv=local`.

## Driving it with verify-skl

Preconditions:

- Podman machine is running and no existing `salt`, `minion01`, or `minion02` containers exist (`"${VERIFY}" doctor` reports absent).
- `EVIDENCE_DIR` is created outside the repository.

- **Launch fresh Salt nodes.** Run `"${VERIFY}" launch --evidence-dir "${EVIDENCE_DIR}"`. Exit code `0`, `04-doctor-post-launch.log` shows `Salt test.ping healthy nodes: 3/3` and `Doctor result: HEALTHY`.
- **Run cold orchestration.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" cluster-bootstrap-orch-cold -- ./tests/e2e/run.sh orch`. Exit code `0` and the Salt summary reports `Succeeded: 15` and `Failed: 0`.
- **Verify cluster state independently.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" cluster-bootstrap-nodes -- "${VERIFY}" exec salt -- kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get nodes,pods -A -o wide`. Exit code `0`, `minion01` and `minion02` are `Ready` (`v1.32.3`), and both `coredns` pods are `Running` (`1/1`).
- **Verify etcd health.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" cluster-bootstrap-etcd -- "${VERIFY}" exec salt -- bash -c "set -a; source /etc/sysconfig/etcdctl; set +a; etcdctl endpoint health --cluster"`. Exit code `0` and all 3 endpoints report `is healthy`.
- **Run idempotent re-orchestration.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" cluster-bootstrap-orch-idempotent -- ./tests/e2e/run.sh orch`. Exit code `0`, summary reports `Succeeded: 15` and `Failed: 0`, and `"${VERIFY}" doctor` remains `HEALTHY`.
- **Proof.** Confirm all captured `.exit` files equal `0` and both cold and idempotent logs record total run time and `Failed: 0`.

## Gotchas

- Cold orchestration downloads apt packages (`packages_ubuntu.sls`) and pulls the CoreDNS image over the network, which can take 6 to 12 minutes depending on mirror speed. Do not kill `base-setup` or `super-master-wait-for-services` prematurely; inspect `/var/log/salt/minion` if progress looks quiet.
- Never start `orch.kubernetes` before `salt.minion`'s async restart completes (`verify-skl launch` enforces this by waiting for every node's `salt-minion` `MainPID` to change).
- Container stand-in differences (for example pre-baked OS packages and host-shared kernel/clock) are documented in `SKILL.md`.
