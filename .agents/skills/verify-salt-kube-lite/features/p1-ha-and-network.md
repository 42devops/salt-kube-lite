# P1 HA and network scalability

P1 high availability and network verification proves that workers route API traffic through the local L4 TCP load balancer (`kube-apiserver-lb` on `127.0.0.1:16443`), that etcd enforces an 8 GiB backend quota with periodic compaction, loopback metrics, and live staggered defragmentation, and that the expanded `10.96.0.0/16` Service CIDR allocates `10.96.0.1` (kubernetes) and `10.96.0.10` (CoreDNS).

## Sub-features

- `ha-local-lb` runs `kube-apiserver-lb.service` (HAProxy L4 TCP passthrough with active TCP health checks) on `127.0.0.1:16443` across worker nodes targeting all `roles:kube-master` backends.
- `ha-worker-kubeconfigs` configures worker `kubelet` and `kube-proxy` kubeconfigs to target `https://127.0.0.1:16443`.
- `etcd-quota-compaction` runs etcd with `--quota-backend-bytes=8589934592`, `--auto-compaction-mode=periodic`, `--auto-compaction-retention=1`, `--enable-v2=false`, and loopback metrics on `http://127.0.0.1:2381/metrics`.
- `etcd-defrag` enables `etcd-defrag.timer` (staggered weekly defrag) and succeeds when `etcd-defrag.service` runs locally against `https://127.0.0.1:2379`.
- `net-service-cidr-16` allocates `10.96.0.1` to `default/kubernetes` and `10.96.0.10` to `kube-system/kube-dns` inside `10.96.0.0/16`.

## How to get to it (user POV)

- Run `make e2e-smoke` (or `./tests/e2e/run.sh smoke`), which executes `[P1 HA & Network Verification]` after the KTHW smoke test and P0 security checks.
- Or run each assertion directly on `salt`, `minion01`, and `minion02` via `verify-skl exec`.

## Driving it with verify-skl

Preconditions:

- Cluster bootstrap (`orch.kubernetes`) has completed and `"${VERIFY}" doctor` reports `Doctor result: HEALTHY`.

- **Verify worker L4 HA proxy.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p1-ha-local-lb -- bash -c "for w in minion01 minion02; do ./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec \$w -- bash -c 'systemctl is-active --quiet kube-apiserver-lb && grep -q https://127.0.0.1:16443 /var/lib/kubelet/kubeconfig && grep -q https://127.0.0.1:16443 /var/lib/kube-proxy/kubeconfig && curl -fsS --max-time 5 --cacert /etc/pki/trust/anchors/DevOps_CA.crt --cert /etc/pki/kubelet.crt --key /etc/pki/kubelet.key https://127.0.0.1:16443/livez | grep -qx ok'; done && echo PASS: worker L4 HA proxy"`. Exit code `0` and stdout prints `PASS: worker L4 HA proxy`.
- **Verify etcd quota, compaction, metrics, and live defrag.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p1-etcd-ha -- "${VERIFY}" exec salt -- bash -c "curl -fsS --max-time 5 http://127.0.0.1:2381/metrics | grep 'etcd_server_quota_backend_bytes 8.589934592e+09' >/dev/null && grep -q -- '--auto-compaction-retention=1' /etc/systemd/system/etcd.service && systemctl is-enabled --quiet etcd-defrag.timer && systemctl start etcd-defrag.service && echo PASS: etcd quota metrics and defrag"`. Exit code `0` and stdout prints `PASS: etcd quota metrics and defrag`.
- **Verify expanded `/16` Service CIDR.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p1-service-cidr -- "${VERIFY}" exec salt -- bash -c "test \"\$(kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get svc kubernetes -o jsonpath='{.spec.clusterIP}')\" = '10.96.0.1' && test \"\$(kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig -n kube-system get svc kube-dns -o jsonpath='{.spec.clusterIP}')\" = '10.96.0.10' && echo PASS: 10.96.0.0/16 CIDR"`. Exit code `0` and stdout prints `PASS: 10.96.0.0/16 CIDR`.
- **Proof.** All three `.exit` files in `${EVIDENCE_DIR}` equal `0` and logs capture the live TLS passthrough `/livez`, Prometheus quota metric, defrag execution, and ClusterIP allocations.

## Gotchas

- `kube-apiserver-lb.service` runs `/usr/sbin/haproxy -Ws -f /etc/haproxy/kube-apiserver-lb.cfg` (uniform `haproxy` package on both Debian/Ubuntu and RHEL/Rocky) and validates the config with `haproxy -c -f` in `ExecStartPre`.
- Changing `services_cidr` (from `10.32.0.0/24` to `10.96.0.0/16`) on an existing cluster requires recreating the `kubernetes` and `kube-dns` Services and rotating `kube-apiserver` certs; always test CIDR changes on a fresh cluster.
- `kube-proxy` `mode: ipvs` requires Linux `ip_vs*` kernel modules, which are absent in the macOS Podman libkrun kernel. IPVS config rendering is covered by `make lint` (`tests/render_test.py`), while live IPVS runtime remains unverified until tested on a Linux VM with `ip_vs` modules loaded.
