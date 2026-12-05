# Workload smoke test

Workload smoke verification proves that the provisioned Kubernetes cluster schedules containerd pods across workers, resolves DNS via CoreDNS, authorizes `kube-apiserver` to `kubelet` exec/log streams via Webhook RBAC, routes NodePort traffic across nodes, and cleans up test workloads cleanly.

## Sub-features

- `smoke-coredns` confirms `deployment/coredns` in `kube-system` is rolled out and ready.
- `smoke-deploy` creates an `nginx` Deployment and waits for pod scheduling and readiness.
- `smoke-exec-logs` runs `kubectl exec` and `kubectl logs` against the running pod (verifying `system:kube-apiserver-to-kubelet` RBAC and kubelet Webhook authz).
- `smoke-nodeport` exposes the Deployment as a `NodePort` Service and fetches HTTP `200 OK` from the worker's NodePort.
- `smoke-cleanup` deletes the test Service, Deployment, and Secret without leaving orphan resources.

## How to get to it (user POV)

- Podman stand-in: run `make e2e-smoke` or `./tests/e2e/run.sh smoke`.
- Local lab target: run `make lab-verify` (or bare-metal `make deploy-verify INVENTORY=inventory/cluster.yaml`).
- Direct on `salt` node: run `sudo bash -s < scripts/smoke-test.sh`.

## Driving it with verify-skl

Preconditions:

- Cluster bootstrap (`orch.kubernetes`) has completed and `"${VERIFY}" doctor` reports `Doctor result: HEALTHY` with `minion01` and `minion02` `Ready`.
- Outbound registry access is available so worker `containerd` can pull `nginx:latest`.

- **Run KTHW smoke script.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" workload-smoke-script -- bash -c './tests/e2e/run.sh smoke'`. Exit code `0`, output includes `nginx version:`, HTTP `200 OK` response headers from `http://<node>:<nodeport>`, and `ALL SMOKE TESTS PASSED!`.
- **Confirm clean post-smoke state.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" workload-smoke-post-state -- "${VERIFY}" exec salt -- kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get deploy,svc,secret -n default`. Exit code `0` and neither `deployment/nginx`, `service/nginx`, nor `secret/kubernetes-the-hard-way` remains.
- **Proof.** Check `workload-smoke-script.log` contains all 6 smoke sections (`[1/6]` through `[6/6]`), the `NodePort` curl `HTTP/1.1 200 OK` header, and `workload-smoke-post-state.log` confirms cleanup.

## Gotchas

- `scripts/smoke-test.sh` pulls `nginx:latest` from Docker Hub; rate-limited or offline environments will fail at `[3/6]` with `ImagePullBackOff` rather than a cluster bug. Report the exact pod event if pull fails; do not weaken the smoke test.
- On a Podman stand-in, `kube-proxy` requires `conntrack.maxPerCore: 0` (already templated in `kube-proxy-config.yaml.jinja`) or `NodePort` rules will not be programmed.
- Running `./tests/e2e/run.sh smoke` also runs the P0 security verification block after `scripts/smoke-test.sh`; inspect both sections in the captured log.
