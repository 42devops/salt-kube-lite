"""Custom Salt execution module for salt-kube-lite node health, certificate, and summary checks.

Usage from Salt Master:
  salt '*' sklite.health
  salt '*' sklite.certs warn_days=90
  salt '*' sklite.summary
"""

from __future__ import annotations

import datetime
import glob
import os
import shutil
import subprocess

__virtualname__ = "sklite"


def __virtual__():
    return __virtualname__


def _service_active(unit: str) -> bool:
    proc = subprocess.run(
        ["systemctl", "is-active", "--quiet", unit],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return proc.returncode == 0


def _chrony_unit() -> str:
    return "chrony" if __grains__.get("os_family") == "Debian" else "chronyd"


def _is_container() -> bool:
    return (
        __grains__.get("virtual", "") in ("container", "lxc", "docker", "podman")
        or __grains__.get("virtual_subtype", "") in ("Docker", "Podman", "LXC")
        or os.path.exists("/run/.containerenv")
        or os.path.exists("/.dockerenv")
    )


def _expected_services(roles: list[str]) -> list[str]:
    units: list[str] = ["salt-minion"]
    if not _is_container() and __salt__["pillar.get"]("chrony:enabled", True):
        units.append(_chrony_unit())
    if "salt" in roles:
        units.append("salt-master")
    if "etcd" in roles:
        units.append("etcd")
    if "kube-master" in roles:
        units.extend(["kube-apiserver", "kube-controller-manager", "kube-scheduler"])
    if "kube-minion" in roles:
        units.extend(["containerd", "kubelet", "kube-proxy"])
        lb_mode = __salt__["pillar.get"]("kubernetes:lookup:kube-apiserver:lb:mode", "local")
        if str(lb_mode).lower() == "local":
            units.append("kube-apiserver-lb")
    return units


def health():
    """Inspect role-scoped systemd services and core host invariants on this minion."""
    roles = list(__grains__.get("roles", []))
    services = {unit: _service_active(unit) for unit in _expected_services(roles)}

    swap_off = True
    try:
        with open("/proc/swaps", "r", encoding="utf-8") as f:
            swap_off = len([line for line in f.read().splitlines()[1:] if line.strip()]) == 0
    except OSError:
        swap_off = True

    checks = {"swap_disabled": swap_off}
    if "kube-minion" in roles:
        checks["br_netfilter_loaded"] = os.path.exists("/proc/sys/net/bridge/bridge-nf-call-iptables")

    all_ok = all(services.values()) and all(checks.values())
    return {
        "healthy": all_ok,
        "node": __grains__.get("nodename", __grains__.get("id", "unknown")),
        "roles": roles,
        "services": services,
        "checks": checks,
    }


def certs(warn_days: int = 90):
    """Audit X.509 certificates under /etc/pki/*.crt and report remaining validity days."""
    now = datetime.datetime.now(datetime.timezone.utc)
    results = {}
    overall = "OK"

    for path in sorted(glob.glob("/etc/pki/*.crt")):
        name = os.path.basename(path)
        proc = subprocess.run(
            ["openssl", "x509", "-noout", "-enddate", "-subject", "-in", path],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            results[name] = {"status": "ERROR", "error": proc.stderr.strip()}
            overall = "ERROR"
            continue

        not_after_raw = ""
        subject = ""
        for line in proc.stdout.splitlines():
            if line.startswith("notAfter="):
                not_after_raw = line.split("=", 1)[1].strip()
            elif line.startswith("subject="):
                subject = line.split("=", 1)[1].strip()

        try:
            expiry = datetime.datetime.strptime(not_after_raw, "%b %d %H:%M:%S %Y %Z").replace(
                tzinfo=datetime.timezone.utc
            )
            days_left = (expiry - now).days
        except ValueError:
            results[name] = {"status": "ERROR", "not_after": not_after_raw, "subject": subject}
            overall = "ERROR"
            continue

        if days_left <= 0:
            status = "EXPIRED"
            overall = "EXPIRED"
        elif days_left <= int(warn_days):
            status = "EXPIRING"
            if overall == "OK":
                overall = "EXPIRING"
        else:
            status = "OK"

        results[name] = {
            "status": status,
            "days_left": days_left,
            "not_after": not_after_raw,
            "subject": subject,
        }

    return {
        "status": overall,
        "warn_days": int(warn_days),
        "count": len(results),
        "certificates": results,
    }


def summary():
    """Return a compact operational summary of this node."""
    netiface = __grains__.get("netiface") or __salt__["pillar.get"]("hw:netiface", "eth1")
    addrs = __grains__.get("ip4_interfaces", {}).get(netiface, [])
    disk = shutil.disk_usage("/")
    return {
        "node": __grains__.get("nodename", __grains__.get("id", "unknown")),
        "ip": addrs[0] if addrs else "unknown",
        "netiface": netiface,
        "roles": list(__grains__.get("roles", [])),
        "os": f"{__grains__.get('osfullname', '')} {__grains__.get('osrelease', '')}".strip(),
        "kernel": __grains__.get("kernelrelease", ""),
        "cpus": __grains__.get("num_cpus", 0),
        "mem_mb": __grains__.get("mem_total", 0),
        "root_free_gb": round(disk.free / (1024**3), 1),
        "kubernetes_version": __salt__["pillar.get"]("kubernetes:lookup:version", "unknown"),
        "bootstrap_complete": bool(__grains__.get("bootstrap_complete", False)),
    }
