---
name: verify-salt-kube-lite
description: End-to-end verification skill for salt-kube-lite (SaltStack 3008 and Kubernetes v1.32.3 cluster provisioning via Makefile and Salt orchestration). Use whenever verifying changes to Salt formulas, pillars, orchestration states, PKI policies, binary versions, or cluster runtime behavior.
---

# Verify salt-kube-lite

Run the minimal verification set matching your change scope. Never claim pass without exit code 0.

## Verification commands

1. **Static lint, template render, versions, and inventory pipeline** (always run first, ~2s):
   ```bash
   make lint
   ```
2. **Full bare-metal pipeline + offline bundle test**:
   ```bash
   uv run --with pyyaml tests/test_baremetal_pipeline.py
   ```
3. **Live 3-node systemd + SSH E2E** (Ubuntu 24.04 default, or `LAB_OS=rocky9`):
   ```bash
   make lab-e2e
   LAB_OS=rocky9 make lab-e2e
   ```
   Verifies SSH preflight, Salt 3008 bootstrap, explicit key acceptance, dry-run plan, `orch.kubernetes`, KTHW smoke test, `aesgcm` Secret encryption, etcd backup and restore drill, flattened mTLS kubeconfig, MOTD, `sklite.{health,certs,drift}`, and forced rolling cert rotation.
4. **Live scale-out/in and online encryption key rotation**:
   ```bash
   make lab-scale
   ```
5. **Live 3-master HAProxy failover drill**:
   ```bash
   make lab-ha-failover
   ```
   Use `LAB_REBUILD=1` after changing `lab/Containerfile.*`, and pass `--keep` to `lab/lab.sh` to keep containers running for inspection.
