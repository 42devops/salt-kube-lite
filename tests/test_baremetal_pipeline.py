#!/usr/bin/env python3
"""Regression tests for inventory rendering, negative validation, CLI surfaces, and offline bundles."""

from __future__ import annotations

import argparse
import copy
import ipaddress
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
RENDER = ROOT / "scripts/render-inventory.py"
DEPLOY = ROOT / "scripts/deploy-baremetal.sh"
OFFLINE = ROOT / "scripts/offline-bundle.sh"


def run(cmd: list[str], check: bool = True) -> subprocess.CompletedProcess[str]:
    p = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
    if check and p.returncode != 0:
        raise AssertionError(f"Failed ({p.returncode}): {' '.join(cmd)}\nSTDOUT:\n{p.stdout}\nSTDERR:\n{p.stderr}")
    return p


def load_yaml(path: Path) -> dict:
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    assert isinstance(data, dict)
    return data


def test_render_inventories() -> None:
    local_params = load_yaml(ROOT / "salt/pillar/local/kube/params.sls")
    k8s_bins = ("kubectl", "kube-apiserver", "kube-controller-manager", "kube-proxy", "kube-scheduler", "kubelet")
    expected_hashes = {c: local_params["kubernetes"]["lookup"][c]["hashes"] for c in k8s_bins}

    with tempfile.TemporaryDirectory(prefix="skl-render-") as tmp:
        out = Path(tmp)
        inv3, inv6 = ROOT / "inventory/cluster.example.yaml", ROOT / "inventory/cluster-ha.example.yaml"

        run([sys.executable, str(RENDER), str(inv3), "--check-only"])
        run([sys.executable, str(RENDER), str(inv3), "--out-dir", str(out)])
        prod = out / "prod"
        for rel in ("top.sls", "common/init.sls", "salt/master.sls", "salt/minion.sls", "salt/mine.sls", "kube/params.sls", "etcd/init.sls"):
            assert (prod / rel).is_file(), f"Missing {rel}"

        assert "prod" in load_yaml(prod / "top.sls")
        m = load_yaml(prod / "salt/master.sls")["salt"]["master"]
        assert m["open_mode"] is False and m["auto_accept"] is False
        mn = load_yaml(prod / "salt/minion.sls")["salt"]["minion"]
        assert mn["saltenv"] == "prod" and mn["pillarenv_from_saltenv"] is True

        params = load_yaml(prod / "kube/params.sls")
        api = params["kubernetes"]["lookup"]["kube-apiserver"]
        assert (api["services_cidr"], api["cluster_ip"], api["lb"]["mode"]) == ("10.96.0.0/16", "10.96.0.1", "local")
        assert params["kubernetes"]["lookup"]["kubelet"]["dns"]["cluster_ip"] == "10.96.0.10"
        assert params["kubernetes"]["lookup"]["runtime_configs"] == []
        assert all(params["kubernetes"]["lookup"][c]["hashes"] == expected_hashes[c] for c in k8s_bins)
        assert len(params["cni"]["pod_cidrs"]) == 2

        env_out = run([sys.executable, str(RENDER), str(inv3), "--emit-env"]).stdout
        assert "INV_ENV=prod" in env_out and "INV_SALT_MASTER_NAME=salt" in env_out and "INV_NODES=(" in env_out
        assert subprocess.run(["bash", "-n"], input=env_out, text=True, capture_output=True).returncode == 0

        run([sys.executable, str(RENDER), str(inv6), "--check-only"])
        run([sys.executable, str(RENDER), str(inv6), "--out-dir", str(out / "ha")])
        ha_p = load_yaml(out / "ha/prod/kube/params.sls")
        assert ha_p["kubernetes"]["lookup"]["kube-apiserver"]["PUBLIC_ADDRESS"] == "10.20.0.100"
        assert ha_p["cni"]["plugin"] == "cilium" and ha_p["cni"]["cilium"]["kube_proxy_replacement"] is True
        nets = [ipaddress.ip_network(c) for c in ha_p["cni"]["pod_cidrs"].values()]
        assert len(nets) == 2 and not nets[0].overlaps(nets[1])
        assert all(n.subnet_of(ipaddress.ip_network("10.200.0.0/16")) for n in nets)
        assert load_yaml(out / "ha/prod/etcd/init.sls")["etcd"]["backup_s3_uri"] == "s3://prod-k8s-etcd-backups/cluster"

        ext = load_yaml(inv6)
        ext["network"]["lb_mode"] = "external"
        ext["private_registry"] = "registry.internal.example.com"
        ext_path = out / "ext.yaml"
        ext_path.write_text(yaml.safe_dump(ext, sort_keys=False), encoding="utf-8")
        run([sys.executable, str(RENDER), str(ext_path), "--out-dir", str(out / "ext")])
        assert load_yaml(out / "ext/prod/kube/params.sls")["kubernetes"]["lookup"]["kube-apiserver"]["lb"]["mode"] == "external"
        assert load_yaml(out / "ext/prod/containerd/init.sls")["private_registry"] == "registry.internal.example.com"
    print("PASS: render-inventory (3-node converged + 6-node HA + --emit-env)")


def test_negative_validations() -> None:
    base = load_yaml(ROOT / "inventory/cluster.example.yaml")
    mutations = [
        ("missing_ca", lambda d: d["nodes"][0].__setitem__("roles", ["salt", "kube-master", "etcd"]), "ca"),
        ("even_etcd", lambda d: d["nodes"][2].__setitem__("roles", ["kube-minion"]), "odd"),
        ("dup_ip", lambda d: d["nodes"][2].__setitem__("ip", d["nodes"][1]["ip"]), "Duplicate node IP"),
        ("bad_subnet", lambda d: d["nodes"][1].__setitem__("ip", "192.168.99.11"), "outside network.mine_subnet_cidr"),
        ("bad_cidr", lambda d: d["network"].__setitem__("services_cidr", "not-a-cidr"), "services_cidr"),
    ]
    with tempfile.TemporaryDirectory(prefix="skl-neg-") as tmp:
        for name, mutate, needle in mutations:
            payload = copy.deepcopy(base)
            mutate(payload)
            p = Path(tmp) / f"{name}.yaml"
            p.write_text(yaml.safe_dump(payload, sort_keys=False), encoding="utf-8")
            proc = run([sys.executable, str(RENDER), str(p), "--check-only"], check=False)
            assert proc.returncode != 0 and needle in (proc.stdout + proc.stderr), f"{name}: {proc.stderr}"
    print(f"PASS: negative inventory validations ({len(mutations)} cases rejected)")


def test_cli_surfaces() -> None:
    lab = ROOT / "lab/lab.sh"
    for s in (DEPLOY, OFFLINE, lab):
        run(["bash", "-n", str(s)])
    deploy_help = run([str(DEPLOY), "--help"]).stdout
    for t in ("preflight", "bootstrap", "accept-keys", "orchestrate", "fetch-kubeconfig", "upgrade", "health", "certs", "add-node"):
        assert t in deploy_help
    lab_help = run([str(lab), "--help"]).stdout
    for t in ("up", "deploy", "day2", "e2e", "ssh", "status", "down"):
        assert t in lab_help
    print("PASS: deploy-baremetal.sh, offline-bundle.sh & lab.sh syntax and CLI surface")


def test_multienv_and_offline() -> None:
    arch = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "amd64"
    run(["make", "all", "env=prod", f"ARCH={arch}"])
    top = load_yaml(ROOT / "dist/salt/prod/top.sls")
    assert "prod" in top and "local" not in top
    for rel in ("top.sls", "kube/ca.sls", "kube/params.sls", "common/packages_ubuntu.sls", "salt/master.sls", "salt/minion.sls", "etcd/init.sls"):
        assert (ROOT / "dist/pillar/prod" / rel).is_file()
    assert load_yaml(ROOT / "dist/pillar/prod/salt/minion.sls")["salt"]["minion"]["saltenv"] == "prod"
    print(f"PASS: multi-env dist build (make all env=prod ARCH={arch})")

    bins = ROOT / "scripts/binaries"
    if (bins / "kube-apiserver").is_file() and any(bins.glob(f"etcd-*-linux-{arch}.tar.gz")):
        with tempfile.TemporaryDirectory(prefix="skl-offline-") as tmp:
            bundle = Path(tmp) / f"bundle-{arch}.tar.gz"
            run([str(OFFLINE), "pack", "--arch", arch, "--env", "prod", "--output", str(bundle)])
            assert bundle.is_file() and bundle.stat().st_size > 1024
            run([str(OFFLINE), "unpack", str(bundle)])
        print(f"PASS: offline-bundle pack/unpack + SHA256SUMS verification (arch={arch})")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--fast", action="store_true")
    args = ap.parse_args()
    test_render_inventories()
    test_negative_validations()
    test_cli_surfaces()
    if not args.fast:
        test_multienv_and_offline()
    print("ALL BAREMETAL PIPELINE TESTS PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
