# Static lint and binary checksum verification

Static validation lets an operator verify Python modules, shell scripts, YAML pillars, 299 Jinja and SLS templates across three OS/arch profiles plus cold empty-mine bootstrap, bare-metal inventory validation, and SHA256-verified GA binaries before booting any nodes.

## Sub-features

- `static-download` downloads or validates cached `amd64` and `arm64` Kubernetes, etcd, containerd, runc, crictl, and CNI binaries against pinned SHA256 checksums.
- `static-lint` validates Python AST syntax, shell `bash -n`, static YAML, and forbidden legacy or insecure patterns.
- `static-render` renders and checks all 299 Salt SLS and Jinja templates across Ubuntu `amd64`, Ubuntu `arm64`, Rocky `x86_64`, and cold empty-mine bootstrap, plus `tests/test_baremetal_pipeline.py --fast`.

## How to get to it (user POV)

- Run `make download` (optionally with `ARCH=amd64` or `ARCH=arm64`) in the repo root.
- Run `make lint` (or `./tests/lint.sh`) in the repo root.

## Driving it with verify-skl

Preconditions:

- `EVIDENCE_DIR` is created outside the repository and `VERIFY=".agents/skills/verify-salt-kube-lite/scripts/verify-skl"`.
- `python3`, `bash`, `curl`, and `ruby` (or PyYAML) are installed on the host.

- **Verify binaries.** Download or check cached GA binaries with SHA256 verification. Run `"${VERIFY}" capture "${EVIDENCE_DIR}" static-lint-download -- make download`. Exit code `0` and stdout ends with `Done! All binaries verified` with zero checksum mismatches.
- **Run full static lint.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" static-lint-make-lint -- make lint`. Exit code `0`, stdout reports `Checked 23 static YAML files OK`, zero forbidden patterns, `RENDER VALIDATION PASSED: 299 templates rendered & semantically verified`, `ALL BAREMETAL PIPELINE TESTS PASSED!`, and `ALL LINT CHECKS PASSED!`.
- **Verify dist build.** Run `"${VERIFY}" capture "${EVIDENCE_DIR}" static-lint-build-dist -- make all`. Exit code `0` and `./dist/salt/local/orch/kubernetes.sls` plus `./dist/formulas/kube-apiserver/files/kube-apiserver` exist on disk.
- **Proof.** Confirm all three `.exit` files in `${EVIDENCE_DIR}` contain `0` and `ls -la "${EVIDENCE_DIR}"` shows all captured `.log` transcripts.

## Gotchas

- `make download` defaults `ARCH` to the host CPU (`arm64` on Apple Silicon, `amd64` on x86_64). Pass `ARCH=amd64` explicitly when preparing binaries for an x86_64 target from an arm64 host.
- `tests/lint.sh` fails if `open_mode: True`, `auto_accept: True`, `api/all=true`, or `fun='nodename'` appears anywhere in active config.
- Passing `make lint` proves template syntax and render invariants only; it does not prove runtime systemd, containerd, or Kubernetes API behavior.
