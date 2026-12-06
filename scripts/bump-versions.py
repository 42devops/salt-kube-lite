#!/usr/bin/env python3
"""Verify or update component versions and SHA256 checksums from versions.yaml.

Modes:
  --check            Verify Makefile, scripts/download.sh, and pillar/local/* match versions.yaml.
  --sync             Apply versions.yaml values to Makefile, scripts/download.sh, and pillar/local/*.
  --fetch            Fetch official amd64/arm64 SHA256 checksums for bumped component versions,
                     update versions.yaml, and sync all repository files.
"""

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
MAKEFILE = ROOT / "Makefile"
DOWNLOAD_SH = ROOT / "scripts" / "download.sh"
KUBE_PARAMS = ROOT / "salt" / "pillar" / "local" / "kube" / "params.sls"
ETCD_PILLAR = ROOT / "salt" / "pillar" / "local" / "etcd" / "init.sls"
CONTAINERD_PILLAR = ROOT / "salt" / "pillar" / "local" / "containerd" / "init.sls"


def fetch_text(url: str) -> str:
    with urllib.request.urlopen(url, timeout=30) as resp:
        return resp.read().decode("utf-8").strip()


def parse_checksum_file(text: str, filename: str) -> str:
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[-1].lstrip("*") == filename:
            return parts[0]
    raise ValueError(f"Checksum for {filename} not found in upstream checksums file")


def fetch_component_hashes(versions: dict[str, Any], targets: set[str]) -> None:
    if "kubernetes" in targets:
        ver = versions["kubernetes"]["version"]
        for comp in versions["kubernetes"]["binaries"]:
            for arch in ("amd64", "arm64"):
                url = f"https://dl.k8s.io/release/{ver}/bin/linux/{arch}/{comp}.sha256"
                versions["kubernetes"]["binaries"][comp][arch] = fetch_text(url).split()[0]

    if "etcd" in targets:
        ver = versions["etcd"]["version"]
        sums = fetch_text(f"https://github.com/etcd-io/etcd/releases/download/{ver}/SHA256SUMS")
        for arch in ("amd64", "arm64"):
            versions["etcd"]["hashes"][arch] = parse_checksum_file(sums, f"etcd-{ver}-linux-{arch}.tar.gz")

    if "containerd" in targets:
        ver = str(versions["containerd"]["version"])
        for arch in ("amd64", "arm64"):
            url = f"https://github.com/containerd/containerd/releases/download/v{ver}/containerd-{ver}-linux-{arch}.tar.gz.sha256sum"
            versions["containerd"]["hashes"][arch] = fetch_text(url).split()[0]

    if "runc" in targets:
        ver = versions["runc"]["version"]
        sums = fetch_text(f"https://github.com/opencontainers/runc/releases/download/{ver}/runc.sha256sum")
        for arch in ("amd64", "arm64"):
            versions["runc"]["hashes"][arch] = parse_checksum_file(sums, f"runc.{arch}")

    if "crictl" in targets:
        ver = versions["crictl"]["version"]
        for arch in ("amd64", "arm64"):
            url = f"https://github.com/kubernetes-sigs/cri-tools/releases/download/{ver}/crictl-{ver}-linux-{arch}.tar.gz.sha256"
            versions["crictl"]["hashes"][arch] = fetch_text(url).split()[0]

    if "cni_plugins" in targets:
        ver = versions["cni_plugins"]["version"]
        for arch in ("amd64", "arm64"):
            url = f"https://github.com/containernetworking/plugins/releases/download/{ver}/cni-plugins-linux-{arch}-{ver}.tgz.sha256"
            versions["cni_plugins"]["hashes"][arch] = fetch_text(url).split()[0]


def check_consistency(versions: dict[str, Any]) -> list[str]:
    errors: list[str] = []

    mk = MAKEFILE.read_text(encoding="utf-8")
    dl = DOWNLOAD_SH.read_text(encoding="utf-8")
    kube = yaml.safe_load(KUBE_PARAMS.read_text(encoding="utf-8"))
    etcd = yaml.safe_load(ETCD_PILLAR.read_text(encoding="utf-8"))
    ctr = yaml.safe_load(CONTAINERD_PILLAR.read_text(encoding="utf-8"))

    mk_expected = {
        "KUBE_VERSION": versions["kubernetes"]["version"],
        "ETCD_VERSION": versions["etcd"]["version"],
        "CNI_PLUGINS_VERSION": versions["cni_plugins"]["version"],
        "CONTAINERD_VERSION": str(versions["containerd"]["version"]),
        "RUNC_VERSION": versions["runc"]["version"],
        "CRICTL_VERSION": versions["crictl"]["version"],
    }
    for var, want in mk_expected.items():
        m = re.search(rf"^{var}\s*\?=\s*(\S+)", mk, re.MULTILINE)
        got = m.group(1) if m else None
        if got != want:
            errors.append(f"Makefile {var}={got!r} != versions.yaml {want!r}")

    dl_expected = {
        "KUBE_VERSION": versions["kubernetes"]["version"],
        "ETCD_VERSION": versions["etcd"]["version"],
        "CNI_PLUGINS_VERSION": versions["cni_plugins"]["version"],
        "CONTAINERD_VERSION": str(versions["containerd"]["version"]),
        "RUNC_VERSION": versions["runc"]["version"],
        "CRITOOLS_VERSION": versions["crictl"]["version"],
    }
    for var, want in dl_expected.items():
        m = re.search(rf'^{var}=\$\{{{var}:-"([^"]+)"\}}', dl, re.MULTILINE)
        got = m.group(1) if m else None
        if got != want:
            errors.append(f"scripts/download.sh {var}={got!r} != versions.yaml {want!r}")

    if kube["kubernetes"]["lookup"]["version"] != versions["kubernetes"]["version"]:
        errors.append("pillar/local/kube/params.sls kubernetes.lookup.version mismatch")
    for comp, hashes in versions["kubernetes"]["binaries"].items():
        if kube["kubernetes"]["lookup"][comp]["hashes"] != hashes:
            errors.append(f"pillar/local/kube/params.sls {comp} hashes mismatch")

    if kube["cni"]["cni_plugins_version"] != versions["cni_plugins"]["version"]:
        errors.append("pillar/local/kube/params.sls cni.cni_plugins_version mismatch")
    if kube["cni"]["cni_plugins_hashes"] != versions["cni_plugins"]["hashes"]:
        errors.append("pillar/local/kube/params.sls cni.cni_plugins_hashes mismatch")
    if kube["addons"]["coredns_version"] != versions["coredns"]["version"]:
        errors.append("pillar/local/kube/params.sls addons.coredns_version mismatch")

    if etcd["etcd"]["version"] != versions["etcd"]["version"]:
        errors.append("pillar/local/etcd/init.sls etcd.version mismatch")
    if etcd["etcd"]["hashes"] != versions["etcd"]["hashes"]:
        errors.append("pillar/local/etcd/init.sls etcd.hashes mismatch")

    if str(ctr["containerd"]["version"]) != str(versions["containerd"]["version"]):
        errors.append("pillar/local/containerd/init.sls containerd.version mismatch")
    if ctr["containerd"]["hashes"] != versions["containerd"]["hashes"]:
        errors.append("pillar/local/containerd/init.sls containerd.hashes mismatch")
    if ctr["runc"]["version"] != versions["runc"]["version"]:
        errors.append("pillar/local/containerd/init.sls runc.version mismatch")
    if ctr["runc"]["hashes"] != versions["runc"]["hashes"]:
        errors.append("pillar/local/containerd/init.sls runc.hashes mismatch")
    if ctr["critools"]["version"] != versions["crictl"]["version"]:
        errors.append("pillar/local/containerd/init.sls critools.version mismatch")
    if ctr["critools"]["hashes"] != versions["crictl"]["hashes"]:
        errors.append("pillar/local/containerd/init.sls critools.hashes mismatch")

    return errors


def replace_block_hashes(text: str, section_key: str, hashes: dict[str, str]) -> str:
    pattern = re.compile(
        rf"(^\s*{re.escape(section_key)}:\n(?:\s+[^\n]+\n)*?\s+hashes:\n\s+amd64:\s*)'?[0-9a-f]{{64}}'?\n(\s+arm64:\s*)'?[0-9a-f]{{64}}'?",
        re.MULTILINE,
    )
    out, count = pattern.subn(rf"\g<1>{hashes['amd64']}\n\g<2>{hashes['arm64']}", text, count=1)
    if count != 1:
        raise ValueError(f"Could not locate hashes block for section '{section_key}'")
    return out


def sync_files(versions: dict[str, Any]) -> None:
    # 1. Makefile
    mk = MAKEFILE.read_text(encoding="utf-8")
    for var, val in {
        "KUBE_VERSION": versions["kubernetes"]["version"],
        "ETCD_VERSION": versions["etcd"]["version"],
        "CNI_PLUGINS_VERSION": versions["cni_plugins"]["version"],
        "CONTAINERD_VERSION": str(versions["containerd"]["version"]),
        "RUNC_VERSION": versions["runc"]["version"],
        "CRICTL_VERSION": versions["crictl"]["version"],
    }.items():
        mk = re.sub(rf"^({var}\s*\?=\s*)\S+", rf"\g<1>{val}", mk, flags=re.MULTILINE)
    MAKEFILE.write_text(mk, encoding="utf-8")

    # 2. scripts/download.sh
    dl = DOWNLOAD_SH.read_text(encoding="utf-8")
    for var, val in {
        "KUBE_VERSION": versions["kubernetes"]["version"],
        "ETCD_VERSION": versions["etcd"]["version"],
        "CNI_PLUGINS_VERSION": versions["cni_plugins"]["version"],
        "CONTAINERD_VERSION": str(versions["containerd"]["version"]),
        "RUNC_VERSION": versions["runc"]["version"],
        "CRITOOLS_VERSION": versions["crictl"]["version"],
    }.items():
        dl = re.sub(rf'^({var}=\$\{{{var}:-")[^"]+("\}})', rf'\g<1>{val}\g<2>', dl, flags=re.MULTILINE)
    DOWNLOAD_SH.write_text(dl, encoding="utf-8")

    # 3. pillar/local/kube/params.sls
    kp = KUBE_PARAMS.read_text(encoding="utf-8")
    kp = re.sub(r"^(\s*version:\s*)\S+", rf"\g<1>{versions['kubernetes']['version']}", kp, count=1, flags=re.MULTILINE)
    for comp, hashes in versions["kubernetes"]["binaries"].items():
        kp = replace_block_hashes(kp, comp, hashes)
    kp = re.sub(
        r"^(\s*cni_plugins_version:\s*)'[^']+'",
        rf"\g<1>'{versions['cni_plugins']['version']}'",
        kp,
        count=1,
        flags=re.MULTILINE,
    )
    kp = re.sub(
        r"(cni_plugins_hashes:\n\s+amd64:\s*)'[0-9a-f]{64}'(\n\s+arm64:\s*)'[0-9a-f]{64}'",
        rf"\g<1>'{versions['cni_plugins']['hashes']['amd64']}'\g<2>'{versions['cni_plugins']['hashes']['arm64']}'",
        kp,
        count=1,
    )
    kp = re.sub(
        r"^(\s*coredns_version:\s*)'[^']+'",
        rf"\g<1>'{versions['coredns']['version']}'",
        kp,
        count=1,
        flags=re.MULTILINE,
    )
    KUBE_PARAMS.write_text(kp, encoding="utf-8")

    # 4. pillar/local/etcd/init.sls
    ep = ETCD_PILLAR.read_text(encoding="utf-8")
    ep = re.sub(r"^(\s*version:\s*)'[^']+'", rf"\g<1>'{versions['etcd']['version']}'", ep, count=1, flags=re.MULTILINE)
    ep = re.sub(
        r"(hashes:\n\s+amd64:\s*)'[0-9a-f]{64}'(\n\s+arm64:\s*)'[0-9a-f]{64}'",
        rf"\g<1>'{versions['etcd']['hashes']['amd64']}'\g<2>'{versions['etcd']['hashes']['arm64']}'",
        ep,
        count=1,
    )
    ETCD_PILLAR.write_text(ep, encoding="utf-8")

    # 5. pillar/local/containerd/init.sls
    cp = CONTAINERD_PILLAR.read_text(encoding="utf-8")
    for sec, key_name in (("containerd", "containerd"), ("critools", "crictl"), ("runc", "runc")):
        cp = re.sub(
            rf"(^{sec}:\n\s+version:\s*)'[^']+'",
            rf"\g<1>'{versions[key_name]['version']}'",
            cp,
            count=1,
            flags=re.MULTILINE,
        )
        cp = replace_block_hashes(cp, sec, versions[key_name]["hashes"])
    CONTAINERD_PILLAR.write_text(cp, encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify or bump pinned component versions and SHA256 hashes.")
    parser.add_argument("--check", action="store_true", help="Verify all files match versions.yaml")
    parser.add_argument("--sync", action="store_true", help="Sync versions.yaml into Makefile, download.sh, and pillars")
    parser.add_argument("--fetch", action="store_true", help="Fetch upstream SHA256 sums for bumped versions")
    parser.add_argument("--kubernetes", help="New Kubernetes version (e.g. v1.32.4)")
    parser.add_argument("--etcd", help="New etcd version (e.g. v3.5.37)")
    parser.add_argument("--containerd", help="New containerd version (e.g. 2.2.11)")
    parser.add_argument("--runc", help="New runc version (e.g. v1.4.5)")
    parser.add_argument("--crictl", help="New crictl version (e.g. v1.32.1)")
    parser.add_argument("--cni-plugins", dest="cni_plugins", help="New CNI plugins version (e.g. v1.6.3)")
    parser.add_argument("--coredns", help="New CoreDNS version (e.g. v1.11.4)")
    args = parser.parse_args()

    versions = yaml.safe_load(VERSIONS_FILE.read_text(encoding="utf-8"))
    bumped: set[str] = set()
    for field in ("kubernetes", "etcd", "containerd", "runc", "crictl", "cni_plugins", "coredns"):
        val = getattr(args, field)
        if val:
            versions[field]["version"] = str(val)
            bumped.add(field)

    if args.fetch:
        targets = bumped if bumped else {"kubernetes", "etcd", "containerd", "runc", "crictl", "cni_plugins"}
        fetch_component_hashes(versions, targets)
        header = (
            "# Single source of truth for component versions and SHA256 checksums.\n"
            "# Verify consistency:   uv run --with pyyaml scripts/bump-versions.py --check\n"
            "# Sync after edits:     uv run --with pyyaml scripts/bump-versions.py --sync\n"
            "# Bump and fetch sums:  uv run --with pyyaml scripts/bump-versions.py --kubernetes v1.32.4 --fetch\n\n"
        )
        VERSIONS_FILE.write_text(header + yaml.safe_dump(versions, sort_keys=False), encoding="utf-8")
        sync_files(versions)
        print(f"Fetched checksums and synced: {', '.join(sorted(targets))}")
        return 0

    if args.sync or bumped:
        if bumped:
            VERSIONS_FILE.write_text(yaml.safe_dump(versions, sort_keys=False), encoding="utf-8")
        sync_files(versions)
        print("Synced versions.yaml to Makefile, scripts/download.sh, and pillar/local/*.")
        return 0

    # Default or --check
    errs = check_consistency(versions)
    if errs:
        print("Version/SHA256 drift detected against versions.yaml:", file=sys.stderr)
        for e in errs:
            print(f"  - {e}", file=sys.stderr)
        return 1
    print("PASS: versions.yaml matches Makefile, scripts/download.sh, and pillar/local/*.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
