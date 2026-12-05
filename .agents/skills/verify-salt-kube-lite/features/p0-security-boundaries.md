# P0 security boundaries

P0 security verification proves that production hardening controls actively block unauthorized access on the live cluster: explicit Salt key acceptance, Salt Mine private-key isolation from workers, role-scoped `x509_v2` signing policies, 1-year leaf certificate validity, loopback control-plane bindings, removal of `api/all=true`, and GA component binaries.

## Sub-features

- `sec-salt-auth` enforces `open_mode: False` and `auto_accept: False` on `salt-master`.
- `sec-mine-acl` denies worker nodes (`roles:kube-minion`) from reading `ca.key`, `sa.key`, and `encryption.key` from Salt Mine.
- `sec-pki-policy` rejects worker attempts to sign certificates under the `kube_master` policy (`O=system:masters`).
- `sec-cert-lifetime` issues ~365-day leaf certificates (`kube-apiserver.crt`, `kubectl-client-cert.crt`) while keeping the root CA at ~10 years.
- `sec-controlplane-flags` binds `kube-controller-manager` and `kube-scheduler` to `127.0.0.1` and omits `--runtime-config=api/all=true` from `kube-apiserver`.
- `sec-ga-binaries` runs GA releases (`etcd 3.5.36`, `containerd 2.2.10`, `runc 1.4.4`, `kubernetes v1.32.3`) with no `-rc` or `-beta` versions.

## How to get to it (user POV)

- Run `make e2e-smoke` (or `./tests/e2e/run.sh smoke`), which executes the `[P0 Security Verification]` suite after `scripts/smoke-test.sh`.
- Or run each negative/positive assertion directly via `salt-call`, `openssl`, `grep`, and binary `--version` commands on `salt` and `minion01`.

## Driving it with verify-skl

Preconditions:

- Cluster bootstrap (`orch.kubernetes`) has completed and `"${VERIFY}" doctor` reports `Doctor result: HEALTHY`.

- **Verify Salt Master auth config.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p0-sec-master-auth -- "${VERIFY}" exec salt -- bash -c "salt-run config.get open_mode; salt-run config.get auto_accept"`. Exit code `0` and both values are `False`.
- **Attempt worker Mine secret exfiltration.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p0-sec-mine-acl -- "${VERIFY}" exec minion01 -- bash -c "for k in ca.key sa.key encryption.key; do out=\$(salt-call --out=json mine.get 'roles:ca' \"\$k\" tgt_type=grain 2>/dev/null); echo \"\$k => \$out\"; echo \"\$out\" | grep -Eq '\"local\":[[:space:]]*\\{\\}' || exit 1; done"`. Exit code `0` and every secret key returns `{}` to `minion01`.
- **Attempt worker `kube_master` cert forgery.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p0-sec-pki-reject -- "${VERIFY}" exec minion01 -- bash -c "out=\$(salt-call --out=json x509.create_certificate path=/tmp/p0-test.crt ca_server=salt signing_policy=kube_master CN=admin O=system:masters private_key=/etc/pki/kubelet.key 2>&1 || true); echo \"\$out\"; echo \"\$out\" | grep -qi 'not permitted'"`. Exit code `0` and output contains `not permitted`, with no `/tmp/p0-test.crt` created.
- **Verify 365-day leaf cert validity.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p0-sec-cert-lifetime -- "${VERIFY}" exec salt -- /opt/saltstack/salt/bin/python3 -c "import datetime,subprocess; fmt='%b %d %H:%M:%S %Y %Z'; [print(c,(datetime.datetime.strptime(o[1].split('=',1)[1].strip(),fmt)-datetime.datetime.strptime(o[0].split('=',1)[1].strip(),fmt)).days) or (_ for _ in ()).throw(AssertionError(c)) if not (360<=(datetime.datetime.strptime(o[1].split('=',1)[1].strip(),fmt)-datetime.datetime.strptime(o[0].split('=',1)[1].strip(),fmt)).days<=366) else None for c in ('/etc/pki/kube-apiserver.crt','/etc/pki/kubectl-client-cert.crt') for o in [subprocess.check_output(['openssl','x509','-in',c,'-noout','-startdate','-enddate'],text=True).splitlines()]]"`. Exit code `0` and both certs report `365` days.
- **Verify control-plane bindings and GA versions.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" p0-sec-flags-and-ga -- bash -c "./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec salt -- bash -c '! grep -q api/all=true /etc/systemd/system/kube-apiserver.service && grep -q -- --bind-address=127.0.0.1 /etc/systemd/system/kube-controller-manager.service && grep -q -- --bind-address=127.0.0.1 /etc/systemd/system/kube-scheduler.service && etcd --version | grep -q 3.5.36' && ./.agents/skills/verify-salt-kube-lite/scripts/verify-skl exec minion01 -- bash -c 'containerd --version | grep -q 2.2.10 && runc --version | grep -q 1.4.4'"`. Exit code `0`.
- **Proof.** All five `.exit` files in `${EVIDENCE_DIR}` equal `0` and transcripts capture the exact denial messages and version strings.

## Gotchas

- `salt-call mine.get` tests must run from a worker node (`minion01` or `minion02`) that lacks `roles:kube-master`; running them on `salt` returns the secrets because `salt` holds `roles:kube-master`.
- `x509_v2` compound `minions:` matching (`G@roles:kube-master`) relies on `peer_run: { .*: [match.compound_matches] }` on `salt-master`. If that `peer_run` rule is missing, signing fails with a compound-match permission error for masters too, not just workers.
- Never assume `signing_policies.conf` changes took effect until `salt-minion` on the CA node has reloaded its `/etc/salt/minion.d/signing_policies.conf`.
