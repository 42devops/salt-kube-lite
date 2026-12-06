#!/usr/bin/env python3
"""Automated regression tests for the bare-metal deployment pipeline.

Verifies:
1. scripts/render-inventory.py against 3-node converged and 6-node HA inventories
   (security invariants, auto-allocated non-overlapping pod CIDRs, derived service/DNS IPs,
   preserved binary SHA256 hashes, --check-only, and --emit-env bash syntax).
2. Negative inventory validation failures (missing ca role, even etcd quorum, duplicate IP,
   IP outside mine_subnet_cidr, invalid CIDR).
3. CLI help and shell syntax checks for deploy-baremetal.sh and offline-bundle.sh.
4. (Full mode, default) Multi-env `make all env=prod` layered dist/ build and air-gapped
   offline bundle pack/unpack round-trip with SHA256SUMS verification.
"""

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
RENDER_SCRIPT = ROOT / "scripts" / "render-inventory.py"
DEPLOY_SCRIPT = ROOT / "scripts" / "deploy-baremetal.sh"
OFFLINE_SCRIPT = ROOT / "scripts" / "offline-bundle.sh"


def run(cmd: list[str], cwd: Path = ROOT, check: bool = True) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(cmd, cwd=cwd, text=True, capture_output=True)
    if check and proc.returncode != 0:
        raise AssertionError(
            f"Command failed ({proc.returncode}): {' '.join(cmd)}\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    return proc


def load_yaml(path: Path) -> dict:
    data = yaml.safe_load(path.read_text(encoding="utf-8"))
    assert isinstance(data, dict), f"Expected YAML mapping in {path}"
    return data


def test_render_3node_and_6node() -> None:
    local_params = load_yaml(ROOT / "salt" / "pillar" / "local" / "kube" / "params.sls")
    k8s_components = (
        "kubectl",
        "kube-apiserver",
        "kube-controller-manager",
        "kube-proxy",
        "kube-scheduler",
        "kubelet",
    )
    expected_hashes = {
        comp: local_params["kubernetes"]["lookup"][comp]["hashes"]
        for comp in k8s_components
    }

    with tempfile.TemporaryDirectory(prefix="skl-render-") as tmp:
        out_base = Path(tmp)

        inv3 = ROOT / "inventory" / "cluster.example.yaml"
        run([sys.executable, str(RENDER_SCRIPT), str(inv3), "--check-only"])
        run([sys.executable, str(RENDER_SCRIPT), str(inv3), "--out-dir", str(out_base)])

        prod_dir = out_base / "prod"
        for rel in (
            "top.sls",
            "common/init.sls",
            "salt/master.sls",
            "salt/minion.sls",
            "salt/mine.sls",
            "kube/params.sls",
            "etcd/init.sls",
        ):
            assert (prod_dir / rel).is_file(), f"Missing rendered file: {rel}"

        top = load_yaml(prod_dir / "top.sls")
        assert "prod" in top and "*" in top["prod"], "top.sls must target env 'prod'"

        master = load_yaml(prod_dir / "salt" / "master.sls")
        assert master["salt"]["master"]["open_mode"] is False
        assert master["salt"]["master"]["auto_accept"] is False

        minion = load_yaml(prod_dir / "salt" / "minion.sls")
        assert minion["salt"]["minion"]["saltenv"] == "prod"
        assert minion["salt"]["minion"]["pillarenv_from_saltenv"] is True

        params = load_yaml(prod_dir / "kube" / "params.sls")
        api = params["kubernetes"]["lookup"]["kube-apiserver"]
        assert api["services_cidr"] == "10.96.0.0/16"
        assert api["cluster_ip"] == "10.96.0.1"
        assert params["kubernetes"]["lookup"]["kubelet"]["dns"]["cluster_ip"] == "10.96.0.10"
        assert api["lb"]["mode"] == "local"
        assert params["kubernetes"]["lookup"]["runtime_configs"] == []
        for comp in k8s_components:
            assert params["kubernetes"]["lookup"][comp]["hashes"] == expected_hashes[comp], (
                f"Binary SHA256 hashes altered for {comp}"
            )
        assert len(params["cni"]["pod_cidrs"]) == 2

        env_proc = run([sys.executable, str(RENDER_SCRIPT), str(inv3), "--emit-env"])
        assert "INV_ENV=prod" in env_proc.stdout
        assert "INV_SALT_MASTER_NAME=salt" in env_proc.stdout
        assert "INV_NODES=(" in env_proc.stdout
        check_sh = subprocess.run(["bash", "-n"], input=env_proc.stdout, text=True, capture_output=True)
        assert check_sh.returncode == 0, f"--emit-env produced invalid bash:\n{check_sh.stderr}"

        inv6 = ROOT / "inventory" / "cluster-ha.example.yaml"
        out_ha = out_base / "ha"
        run([sys.executable, str(RENDER_SCRIPT), str(inv6), "--check-only"])
        run([sys.executable, str(RENDER_SCRIPT), str(inv6), "--out-dir", str(out_ha)])

        ha_params = load_yaml(out_ha / "prod" / "kube" / "params.sls")
        ha_api = ha_params["kubernetes"]["lookup"]["kube-apiserver"]
        assert ha_api["lb"]["mode"] == "local"
        assert ha_api["PUBLIC_ADDRESS"] == "10.20.0.100"
        assert ha_params["cni"]["plugin"] == "cilium"
        assert ha_params["cni"]["cilium"]["kube_proxy_replacement"] is True

        cidrs = list(ha_params["cni"]["pod_cidrs"].values())
        assert len(cidrs) == 2, f"Expected 2 worker pod CIDRs, got {cidrs}"
        nets = [ipaddress.ip_network(c) for c in cidrs]
        assert not nets[0].overlaps(nets[1]), f"Overlapping pod CIDRs: {cidrs}"
        cluster_net = ipaddress.ip_network("10.200.0.0/16")
        for n in nets:
            assert n.subnet_of(cluster_net), f"{n} not inside {cluster_net}"

        ha_etcd = load_yaml(out_ha / "prod" / "etcd" / "init.sls")
        assert ha_etcd["etcd"]["initial-cluster-token"] == "k8s-prod-etcd-cluster"
        assert ha_etcd["etcd"]["backup_s3_uri"] == "s3://prod-k8s-etcd-backups/cluster"

        # 3. External LB + private_registry override
        ext_inv = load_yaml(inv6)
        ext_inv["network"]["lb_mode"] = "external"
        ext_inv["private_registry"] = "registry.internal.example.com"
        ext_inv_path = out_base / "ext.yaml"
        ext_inv_path.write_text(yaml.safe_dump(ext_inv, sort_keys=False), encoding="utf-8")
        out_ext = out_base / "ext"
        run([sys.executable, str(RENDER_SCRIPT), str(ext_inv_path), "--out-dir", str(out_ext)])
        ext_params = load_yaml(out_ext / "prod" / "kube" / "params.sls")
        assert ext_params["kubernetes"]["lookup"]["kube-apiserver"]["lb"]["mode"] == "external"
        assert ext_params["private_registry"] == "registry.internal.example.com"
        ext_ctr = load_yaml(out_ext / "prod" / "containerd" / "init.sls")
        assert ext_ctr["private_registry"] == "registry.internal.example.com"

    print("PASS: render-inventory (3-node converged + 6-node HA + --emit-env)")


def test_negative_validations() -> None:
    base = load_yaml(ROOT / "inventory" / "cluster.example.yaml")

    cases = []

    missing_ca = copy.deepcopy(base)
    missing_ca["nodes"][0]["roles"] = ["salt", "kube-master", "etcd"]
    cases.append(("missing ca role", missing_ca, "ca"))

    even_etcd = copy.deepcopy(base)
    even_etcd["nodes"][2]["roles"] = ["kube-minion"]
    cases.append(("even etcd count", even_etcd, "odd"))

    dup_ip = copy.deepcopy(base)
    dup_ip["nodes"][2]["ip"] = dup_ip["nodes"][1]["ip"]
    cases.append(("duplicate node IP", dup_ip, "Duplicate node IP"))

    out_of_subnet = copy.deepcopy(base)
    out_of_subnet["nodes"][1]["ip"] = "192.168.99.11"
    cases.append(("IP outside mine_subnet_cidr", out_of_subnet, "outside network.mine_subnet_cidr"))

    bad_cidr = copy.deepcopy(base)
    bad_cidr["network"]["services_cidr"] = "not-a-cidr"
    cases.append(("invalid services_cidr", bad_cidr, "services_cidr"))

    with tempfile.TemporaryDirectory(prefix="skl-neg-") as tmp:
        for label, payload, expected_substr in cases:
            inv_path = Path(tmp) / f"{label.replace(' ', '_')}.yaml"
            inv_path.write_text(yaml.safe_dump(payload, sort_keys=False), encoding="utf-8")
            proc = run([sys.executable, str(RENDER_SCRIPT), str(inv_path), "--check-only"], check=False)
            assert proc.returncode != 0, f"Case '{label}' unexpectedly succeeded"
            combined = proc.stdout + proc.stderr
            assert expected_substr in combined, (
                f"Case '{label}' failed without expected message '{expected_substr}':\n{combined}"
            )

    print(f"PASS: negative inventory validations ({len(cases)} cases rejected)")


def test_cli_surfaces() -> None:
    lab_script = ROOT / "lab" / "lab.sh"
    run(["bash", "-n", str(DEPLOY_SCRIPT)])
    run(["bash", "-n", str(OFFLINE_SCRIPT)])
    run(["bash", "-n", str(lab_script)])
    help_proc = run([str(DEPLOY_SCRIPT), "--help"])
    for token in ("preflight", "bootstrap", "accept-keys", "orchestrate", "fetch-kubeconfig", "upgrade", "health", "certs", "add-node"):
        assert token in help_proc.stdout, f"Missing command '{token}' in deploy-baremetal.sh --help"
    lab_help = run([str(lab_script), "--help"])
    for token in ("up", "deploy", "day2", "e2e", "ssh", "status", "down"):
        assert token in lab_help.stdout, f"Missing command '{token}' in lab.sh --help"
    print("PASS: deploy-baremetal.sh, offline-bundle.sh & lab.sh syntax and CLI surface")


def test_multienv_dist_and_offline_bundle() -> None:
    host_arch = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "amd64"

    run(["make", "all", "env=prod", f"ARCH={host_arch}"])

    dist_top = ROOT / "dist" / "salt" / "prod" / "top.sls"
    assert dist_top.is_file(), "dist/salt/prod/top.sls missing"
    top_data = load_yaml(dist_top)
    assert "prod" in top_data and "local" not in top_data, f"Unexpected dist top.sls keys: {list(top_data)}"

    dist_pillar_prod = ROOT / "dist" / "pillar" / "prod"
    for rel in (
        "top.sls",
        "kube/ca.sls",
        "kube/params.sls",
        "common/packages_ubuntu.sls",
        "salt/master.sls",
        "salt/minion.sls",
        "etcd/init.sls",
    ):
        assert (dist_pillar_prod / rel).is_file(), f"Missing layered dist pillar file: {rel}"

    minion_data = load_yaml(dist_pillar_prod / "salt" / "minion.sls")
    assert minion_data["salt"]["minion"]["saltenv"] == "prod"
    assert minion_data["salt"]["minion"]["pillarenv_from_saltenv"] is True

    print(f"PASS: multi-env dist build (make all env=prod ARCH={host_arch})")

    binaries_dir = ROOT / "scripts" / "binaries"
    k8s_cached = (
        (binaries_dir / "kube-apiserver").is_file()
        and any(binaries_dir.glob(f"etcd-*-linux-{host_arch}.tar.gz"))
    )
    if k8s_cached:
        with tempfile.TemporaryDirectory(prefix="skl-offline-") as tmp:
            bundle_path = Path(tmp) / f"test-bundle-{host_arch}.tar.gz"
            run([
                str(OFFLINE_SCRIPT),
                "pack",
                "--arch",
                host_arch,
                "--env",
                "prod",
                "--output",
                str(bundle_path),
            ])
            assert bundle_path.is_file() and bundle_path.stat().st_size > 1024
            run([str(OFFLINE_SCRIPT), "unpack", str(bundle_path)])
        print(f"PASS: offline-bundle pack/unpack + SHA256SUMS verification (arch={host_arch})")
    else:
        print(f"SKIP: offline-bundle pack (no cached {host_arch} binaries in scripts/binaries/)")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify bare-metal deployment pipeline.")
    parser.add_argument(
        "--fast",
        action="store_true",
        help="Run read-only inventory, validation, and CLI checks without writing dist/ or tarballs.",
    )
    args = parser.parse_args()

    test_render_3node_and_6node()
    test_negative_validations()
    test_cli_surfaces()
    if not args.fast:
        test_multienv_dist_and_offline_bundle()
    print("ALL BAREMETAL PIPELINE TESTS PASSED!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
