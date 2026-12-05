#!/usr/bin/env bash
#
# Static lint and sanity checks for salt-kube-lite

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

ERRORS=0

echo "=== [1/3] Checking Shell scripts syntax (bash -n) ==="
for shfile in scripts/download.sh scripts/smoke-test.sh scripts/deploy-baremetal.sh scripts/offline-bundle.sh scripts/lab.sh tests/lint.sh tests/e2e/run.sh; do
  if [ -f "${shfile}" ]; then
    if ! bash -n "${shfile}"; then
      echo "FAIL: Shell syntax error in ${shfile}"
      ERRORS=$((ERRORS + 1))
    fi
  fi
done
echo "Shell syntax check complete."

echo ""
echo "=== [2/3] Checking for known removed/deprecated patterns ==="
BAD_PATTERNS=(
  "salt\.ext\.six"
  "service\.systemctl_restart"
  "\.jinjia"
  "kube-porxy"
  "storage\.googleapis\.com/kubernetes-release"
  "audit\.k8s\.io/v1beta1"
  "rbac\.authorization\.k8s\.io/v1beta1"
  "kubescheduler\.config\.k8s\.io/v1beta"
  "bootstrap\.saltstack\.com"
  "repo\.saltstack\.com"
  "--service-account-issuer=="
  "--container-runtime=remote"
  "--network-plugin=cni"
  "beta\.kubernetes\.io/os"
  "open_mode:[[:space:]]*True"
  "auto_accept:[[:space:]]*True"
  "api/all=true"
  "file\.directory_exists.*ca\.key"
  "file\.directory_exists.*sa\.key"
  "bebeacons:"
  "python-m2crypto"
  "python2-"
  "fun=['\"]nodename['\"]"
)

GREP_ARGS=()
for pat in "${BAD_PATTERNS[@]}"; do
  GREP_ARGS+=(-e "${pat}")
done

if grep -rnIE --exclude-dir=.git --exclude-dir=dist --exclude-dir=binaries --exclude-dir=.cache --exclude="lint.sh" --exclude="pillar.example" "${GREP_ARGS[@]}" _grains _modules _states formulas pillar salt scripts Makefile 2>/dev/null; then
  echo "FAIL: Found deprecated/broken pattern(s) above."
  ERRORS=$((ERRORS + 1))
fi
echo "Deprecated pattern scan complete."

echo ""
echo "=== [3/3] Checking Python AST, static YAML, versions.yaml, SLS/Jinja rendering, and bare-metal pipeline ==="
PY_CMD=()
if python3 -c "import jinja2, yaml" 2>/dev/null; then
  PY_CMD=(python3 -B)
elif command -v uv >/dev/null 2>&1; then
  PY_CMD=(uv run --with jinja2 --with pyyaml python3 -B)
else
  echo "Neither uv nor (jinja2+pyyaml) found; running Python AST check only."
  PY_CMD=(python3 -B)
fi

if ! "${PY_CMD[@]}" - <<'PY'
import ast
import glob
import pathlib
import runpy
import sys

errors = 0

# 1. Python syntax across all repository Python files
py_files = sorted(
    p for d in ("_grains", "_modules", "_states", "scripts", "tests")
    for p in pathlib.Path(d).rglob("*.py")
    if ".cache" not in p.parts and "binaries" not in p.parts
)
for path in py_files:
    try:
        ast.parse(path.read_text(encoding="utf-8"), str(path))
    except SyntaxError as exc:
        print(f"FAIL: Python syntax error in {path}: {exc}")
        errors += 1
print(f"Checked {len(py_files)} Python files AST OK.")

try:
    import jinja2  # noqa: F401
    import yaml
except ImportError:
    sys.exit(1 if errors else 0)

# 2. Static YAML syntax
static_yaml_files = sorted(set(
    glob.glob("pillar/**/*.sls", recursive=True)
    + glob.glob("inventory/*.yaml")
    + ["versions.yaml", "salt/local/top.sls", "formulas/caserver/files/signing_policies.conf"]
))
for path in static_yaml_files:
    text = pathlib.Path(path).read_text(encoding="utf-8")
    if "{%" in text or "{{" in text:
        continue
    try:
        list(yaml.safe_load_all(text))
    except Exception as exc:
        print(f"FAIL: Invalid YAML in {path}: {exc}")
        errors += 1
print(f"Checked {len(static_yaml_files)} static YAML files OK (PyYAML).")

# 3. Single-process execution of bump-versions, render_test, and bare-metal pipeline tests
def run_script(script_path: str, args: list[str]) -> int:
    old_argv = sys.argv
    sys.argv = [script_path, *args]
    try:
        runpy.run_path(script_path, run_name="__main__")
        return 0
    except SystemExit as exc:
        if exc.code in (None, 0):
            return 0
        return int(exc.code) if isinstance(exc.code, int) else 1
    finally:
        sys.argv = old_argv

for script, args in (
    ("scripts/bump-versions.py", ["--check"]),
    ("tests/render_test.py", []),
    ("tests/test_baremetal_pipeline.py", ["--fast"]),
):
    rc = run_script(script, args)
    if rc != 0:
        print(f"FAIL: {script} exited with code {rc}")
        errors += 1

sys.exit(1 if errors else 0)
PY
then
  ERRORS=$((ERRORS + 1))
fi

if [ "${ERRORS}" -gt 0 ]; then
  echo ""
  echo "Lint failed with ${ERRORS} error(s)."
  exit 1
fi

echo ""
echo "ALL LINT CHECKS PASSED!"
