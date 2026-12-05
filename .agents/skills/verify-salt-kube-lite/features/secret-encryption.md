# Secret encryption at rest

Secret encryption at rest ensures that Kubernetes Secrets written through `kube-apiserver` are encrypted in etcd using a cluster-unique `aesgcm` key generated on the CA node (never hardcoded in Git), and that raw etcd reads contain the `k8s:enc:aesgcm:v1:key1` ciphertext prefix with no plaintext Secret value.

## Sub-features

- `enc-dynamic-key` generates a 32-byte random base64 key at `/etc/pki/encryption-key` (`mode 0400`) on `roles:ca` when no external Vault/SDB pillar key is supplied.
- `enc-config-aesgcm` renders `/var/lib/kubernetes/encryption-config.yaml` (`mode 0600`) with primary provider `aesgcm` and fallback `identity: {}`.
- `enc-etcd-ciphertext` stores created Kubernetes Secrets in etcd with prefix `k8s:enc:aesgcm:v1:key1` and hides the plaintext payload.

## How to get to it (user POV)

- Provision the cluster (`make e2e` or `make init`) with empty `encryption_key` in `pillar/local/kube/params.sls`.
- Create a Secret via `kubectl create secret generic ...` and inspect `/registry/secrets/...` directly via `etcdctl get`.

## Driving it with verify-skl

Preconditions:

- Cluster bootstrap (`orch.kubernetes`) has completed and `"${VERIFY}" doctor` reports `Doctor result: HEALTHY`.
- No Secret named `verify-enc-test` exists in namespace `default`.

- **Check key and config permissions.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" secret-encryption-files -- "${VERIFY}" exec salt -- bash -c "stat -c '%a %n' /etc/pki/encryption-key /var/lib/kubernetes/encryption-config.yaml && grep -E 'aesgcm:|name:' /var/lib/kubernetes/encryption-config.yaml"`. Exit code `0`, permissions are `400` and `600`, and `aesgcm:` is present.
- **Create test Secret.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" secret-encryption-create -- "${VERIFY}" exec salt -- kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig create secret generic verify-enc-test --from-literal=token=super-secret-value-123`. Exit code `0` and stdout prints `secret/verify-enc-test created`.
- **Inspect raw etcd storage.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" secret-encryption-etcd-raw -- "${VERIFY}" exec salt -- bash -c "set -a; source /etc/sysconfig/etcdctl; set +a; raw=\$(etcdctl get /registry/secrets/default/verify-enc-test --print-value-only | tr -cd '[:print:]'); echo \"\${raw}\" | grep -q 'k8s:enc:aesgcm:v1:key1' && ! echo \"\${raw}\" | grep -q 'super-secret-value-123' && echo 'PASS: aesgcm ciphertext verified, plaintext absent'"`. Exit code `0` and stdout reads `PASS: aesgcm ciphertext verified, plaintext absent`.
- **Confirm API round-trip decryption.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" secret-encryption-readback -- "${VERIFY}" exec salt -- kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig get secret verify-enc-test -o jsonpath='{.data.token}'`. Exit code `0` and base64-decoded value equals `super-secret-value-123`.
- **Remove test Secret.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" secret-encryption-cleanup -- "${VERIFY}" exec salt -- kubectl --kubeconfig=/var/lib/kubernetes/admin.kubeconfig delete secret verify-enc-test`. Exit code `0`.
- **Proof.** Keep all five `.log`/`.exit` artifacts in `${EVIDENCE_DIR}`; together they prove permissions, write action, encrypted etcd persistence without plaintext, API readback, and cleanup.

## Gotchas

- Never print the full `/var/lib/kubernetes/encryption-config.yaml` or `/etc/pki/encryption-key` into evidence logs; assert only file modes, provider names, and key names so real secrets are not leaked into `/tmp`.
- `etcdctl` requires TLS environment variables from `/etc/sysconfig/etcdctl` (`ETCDCTL_ENDPOINTS`, `ETCDCTL_CACERT`, `ETCDCTL_CERT`, `ETCDCTL_KEY`); without sourcing it, `etcdctl get` fails with connection refused or TLS handshake errors.
