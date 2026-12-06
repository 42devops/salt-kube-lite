#!/usr/bin/env python3
"""Verify or sync pinned component versions and SHA256 hashes from versions.yaml."""

from __future__ import annotations

import argparse
import re
import sys
import urllib.request
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parent.parent
VERSIONS_FILE = ROOT / "versions.yaml"
KUBE_PARAMS = ROOT / "salt/pillar/local/kube/params.sls"
ETCD_PILLAR = ROOT / "salt/pillar/local/etcd/init.sls"
CONTAINERD_PILLAR = ROOT / "salt/pillar/local/containerd/init.sls"


def fetch_text(url: str) -> str:
    with urllib.request.urlopen(url, timeout=30) as resp:
        return resp.read().decode("utf-8").strip()


def parse_checksum(text: str, filename: str) -> str:
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[-1].lstrip("*") == filename:
            return parts[0]
    raise ValueError(f"Checksum for {filename} not found")


def fetch_hashes(v: dict[str, Any], targets: set[str]) -> None:
    if "kubernetes" in targets:
        ver = v["kubernetes"]["version"]
        for c in v["kubernetes"]["binaries"]:
            for a in ("amd64", "arm64"):
                v["kubernetes"]["binaries"][c][a] = fetch_text(f"https://dl.k8s.io/release/{ver}/bin/linux/{a}/{c}.sha256").split()[0]
    if "etcd" in targets:
        ver = v["etcd"]["version"]
        sums = fetch_text(f"https://github.com/etcd-io/etcd/releases/download/{ver}/SHA256SUMS")
        for a in ("amd64", "arm64"):
            v["etcd"]["hashes"][a] = parse_checksum(sums, f"etcd-{ver}-linux-{a}.tar.gz")
    if "containerd" in targets:
        ver = str(v["containerd"]["version"])
        for a in ("amd64", "arm64"):
            v["containerd"]["hashes"][a] = fetch_text(f"https://github.com/containerd/containerd/releases/download/v{ver}/containerd-{ver}-linux-{a}.tar.gz.sha256sum").split()[0]
    if "runc" in targets:
        ver = v["runc"]["version"]
        sums = fetch_text(f"https://github.com/opencontainers/runc/releases/download/{ver}/runc.sha256sum")
        for a in ("amd64", "arm64"):
            v["runc"]["hashes"][a] = parse_checksum(sums, f"runc.{a}")
    if "crictl" in targets:
        ver = v["crictl"]["version"]
        for a in ("amd64", "arm64"):
            v["crictl"]["hashes"][a] = fetch_text(f"https://github.com/kubernetes-sigs/cri-tools/releases/download/{ver}/crictl-{ver}-linux-{a}.tar.gz.sha256").split()[0]
    if "cni_plugins" in targets:
        ver = v["cni_plugins"]["version"]
        for a in ("amd64", "arm64"):
            v["cni_plugins"]["hashes"][a] = fetch_text(f"https://github.com/containernetworking/plugins/releases/download/{ver}/cni-plugins-linux-{a}-{ver}.tgz.sha256").split()[0]


def check_consistency(v: dict[str, Any]) -> list[str]:
    kube = yaml.safe_load(KUBE_PARAMS.read_text(encoding="utf-8"))
    etcd = yaml.safe_load(ETCD_PILLAR.read_text(encoding="utf-8"))
    ctr = yaml.safe_load(CONTAINERD_PILLAR.read_text(encoding="utf-8"))
    pairs = [
        ("kube/params kubernetes.lookup.version", kube["kubernetes"]["lookup"]["version"], v["kubernetes"]["version"]),
        ("kube/params cni.cni_plugins_version", kube["cni"]["cni_plugins_version"], v["cni_plugins"]["version"]),
        ("kube/params cni.cni_plugins_hashes", kube["cni"]["cni_plugins_hashes"], v["cni_plugins"]["hashes"]),
        ("kube/params addons.coredns_version", kube["addons"]["coredns_version"], v["coredns"]["version"]),
        ("etcd/init etcd.version", etcd["etcd"]["version"], v["etcd"]["version"]),
        ("etcd/init etcd.hashes", etcd["etcd"]["hashes"], v["etcd"]["hashes"]),
        ("containerd/init containerd.version", str(ctr["containerd"]["version"]), str(v["containerd"]["version"])),
        ("containerd/init containerd.hashes", ctr["containerd"]["hashes"], v["containerd"]["hashes"]),
        ("containerd/init runc.version", ctr["runc"]["version"], v["runc"]["version"]),
        ("containerd/init runc.hashes", ctr["runc"]["hashes"], v["runc"]["hashes"]),
        ("containerd/init critools.version", ctr["critools"]["version"], v["crictl"]["version"]),
        ("containerd/init critools.hashes", ctr["critools"]["hashes"], v["crictl"]["hashes"]),
    ] + [(f"kube/params {c}.hashes", kube["kubernetes"]["lookup"][c]["hashes"], h) for c, h in v["kubernetes"]["binaries"].items()]
    return [f"{label} mismatch" for label, got, want in pairs if got != want]


def replace_hashes(text: str, section: str, hashes: dict[str, str]) -> str:
    pat = re.compile(rf"(^\s*{re.escape(section)}:\n(?:\s+[^\n]+\n)*?\s+hashes:\n\s+amd64:\s*)'?[0-9a-f]{{64}}'?\n(\s+arm64:\s*)'?[0-9a-f]{{64}}'?", re.MULTILINE)
    out, n = pat.subn(rf"\g<1>{hashes['amd64']}\n\g<2>{hashes['arm64']}", text, count=1)
    if n != 1:
        raise ValueError(f"Could not locate hashes block for '{section}'")
    return out


def sync_pillars(v: dict[str, Any]) -> None:
    kp = KUBE_PARAMS.read_text(encoding="utf-8")
    kp = re.sub(r"^(\s*version:\s*)\S+", rf"\g<1>{v['kubernetes']['version']}", kp, count=1, flags=re.MULTILINE)
    for comp, hashes in v["kubernetes"]["binaries"].items():
        kp = replace_hashes(kp, comp, hashes)
    kp = re.sub(r"^(\s*cni_plugins_version:\s*)'[^']+'", rf"\g<1>'{v['cni_plugins']['version']}'", kp, count=1, flags=re.MULTILINE)
    kp = re.sub(r"(cni_plugins_hashes:\n\s+amd64:\s*)'[0-9a-f]{64}'(\n\s+arm64:\s*)'[0-9a-f]{64}'",
                rf"\g<1>'{v['cni_plugins']['hashes']['amd64']}'\g<2>'{v['cni_plugins']['hashes']['arm64']}'", kp, count=1)
    kp = re.sub(r"^(\s*coredns_version:\s*)'[^']+'", rf"\g<1>'{v['coredns']['version']}'", kp, count=1, flags=re.MULTILINE)
    KUBE_PARAMS.write_text(kp, encoding="utf-8")

    ep = ETCD_PILLAR.read_text(encoding="utf-8")
    ep = re.sub(r"^(\s*version:\s*)'[^']+'", rf"\g<1>'{v['etcd']['version']}'", ep, count=1, flags=re.MULTILINE)
    ep = re.sub(r"(hashes:\n\s+amd64:\s*)'[0-9a-f]{64}'(\n\s+arm64:\s*)'[0-9a-f]{64}'",
                rf"\g<1>'{v['etcd']['hashes']['amd64']}'\g<2>'{v['etcd']['hashes']['arm64']}'", ep, count=1)
    ETCD_PILLAR.write_text(ep, encoding="utf-8")

    cp = CONTAINERD_PILLAR.read_text(encoding="utf-8")
    for sec, key in (("containerd", "containerd"), ("critools", "crictl"), ("runc", "runc")):
        cp = re.sub(rf"(^{sec}:\n\s+version:\s*)'[^']+'", rf"\g<1>'{v[key]['version']}'", cp, count=1, flags=re.MULTILINE)
        cp = replace_hashes(cp, sec, v[key]["hashes"])
    CONTAINERD_PILLAR.write_text(cp, encoding="utf-8")


def main() -> int:
    p = argparse.ArgumentParser(description="Verify or bump pinned component versions and SHA256 hashes.")
    p.add_argument("--check", action="store_true")
    p.add_argument("--sync", action="store_true")
    p.add_argument("--fetch", action="store_true")
    for f in ("kubernetes", "etcd", "containerd", "runc", "crictl", "cni-plugins", "coredns"):
        p.add_argument(f"--{f}", dest=f.replace("-", "_"))
    args = p.parse_args()

    v = yaml.safe_load(VERSIONS_FILE.read_text(encoding="utf-8"))
    bumped = {f for f in ("kubernetes", "etcd", "containerd", "runc", "crictl", "cni_plugins", "coredns") if getattr(args, f)}
    for f in bumped:
        v[f]["version"] = str(getattr(args, f))

    if args.fetch:
        targets = bumped or {"kubernetes", "etcd", "containerd", "runc", "crictl", "cni_plugins"}
        fetch_hashes(v, targets)
        header = "# Single source of truth for component versions and SHA256 checksums.\n\n"
        VERSIONS_FILE.write_text(header + yaml.safe_dump(v, sort_keys=False), encoding="utf-8")
        sync_pillars(v)
        print(f"Fetched checksums and synced: {', '.join(sorted(targets))}")
        return 0
    if args.sync or bumped:
        if bumped:
            VERSIONS_FILE.write_text(yaml.safe_dump(v, sort_keys=False), encoding="utf-8")
        sync_pillars(v)
        print("Synced versions.yaml to salt/pillar/local/*.")
        return 0

    errs = check_consistency(v)
    if errs:
        print("Version/SHA256 drift detected against versions.yaml:\n  - " + "\n  - ".join(errs), file=sys.stderr)
        return 1
    print("PASS: versions.yaml matches salt/pillar/local/*.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
