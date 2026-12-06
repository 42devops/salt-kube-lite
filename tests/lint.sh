#!/usr/bin/env bash
# Static lint, syntax, YAML, version consistency, template render, and pipeline checks.
set -euo pipefail
cd "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "=== [1/3] Shell syntax (bash -n) ==="
for f in scripts/*.sh lab/lab.sh tests/lint.sh; do bash -n "$f"; done

echo "=== [2/3] Deprecated / broken pattern scan ==="
PATS=(
  "salt\.ext\.six" "service\.systemctl_restart" "\.jinjia" "kube-porxy"
  "storage\.googleapis\.com/kubernetes-release" "audit\.k8s\.io/v1beta1"
  "rbac\.authorization\.k8s\.io/v1beta1" "kubescheduler\.config\.k8s\.io/v1beta"
  "bootstrap\.saltstack\.com" "repo\.saltstack\.com" "--service-account-issuer=="
  "--container-runtime=remote" "--network-plugin=cni" "beta\.kubernetes\.io/os"
  "open_mode:[[:space:]]*True" "auto_accept:[[:space:]]*True" "api/all=true"
  "file\.directory_exists.*(ca|sa)\.key" "bebeacons:" "python-m2crypto" "python2-"
  "fun=['\"]nodename['\"]" "caasp_(cmd|retriable|filters|pillar)"
)
ARGS=(); for p in "${PATS[@]}"; do ARGS+=(-e "$p"); done
if grep -rnIE --exclude-dir=.git --exclude-dir=dist --exclude-dir=binaries --exclude-dir=.cache --exclude="lint.sh" "${ARGS[@]}" salt scripts lab Makefile 2>/dev/null; then
  echo "FAIL: Found deprecated/broken pattern(s) above." >&2; exit 1
fi

echo "=== [3/3] Python AST, static YAML, versions.yaml, SLS/Jinja render & pipeline ==="
if python3 -c "import jinja2, yaml" 2>/dev/null; then PY=(python3 -B)
else PY=(uv run --with jinja2 --with pyyaml python3 -B); fi

"${PY[@]}" - <<'PY'
import ast, glob, pathlib, runpy, sys, yaml

py_files = sorted(p for d in ("salt", "scripts", "tests") for p in pathlib.Path(d).rglob("*.py") if ".cache" not in p.parts and "binaries" not in p.parts)
for p in py_files:
    ast.parse(p.read_text(encoding="utf-8"), str(p))
print(f"Checked {len(py_files)} Python files AST OK.")

yaml_files = sorted(set(glob.glob("salt/pillar/**/*.sls", recursive=True) + glob.glob("inventory/*.yaml") + ["versions.yaml", "salt/states/top.sls", "salt/formulas/caserver/files/signing_policies.conf"]))
for p in yaml_files:
    text = pathlib.Path(p).read_text(encoding="utf-8")
    if "{%" not in text and "{{" not in text:
        list(yaml.safe_load_all(text))
print(f"Checked {len(yaml_files)} static YAML files OK.")

for script, args in (("scripts/bump-versions.py", ["--check"]), ("tests/render_test.py", []), ("tests/test_baremetal_pipeline.py", ["--fast"])):
    old = sys.argv; sys.argv = [script, *args]
    try:
        runpy.run_path(script, run_name="__main__")
    except SystemExit as e:
        if e.code not in (None, 0):
            sys.exit(int(e.code) if isinstance(e.code, int) else 1)
    finally:
        sys.argv = old
PY
echo "ALL LINT CHECKS PASSED!"
