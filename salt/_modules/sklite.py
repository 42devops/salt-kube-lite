"""Custom Salt execution module for salt-kube-lite SRE health, cert, drift, and summary checks.

Usage from Salt Master:
  salt '*' sklite.health
  salt '*' sklite.certs warn_days=90
  salt '*' sklite.drift
  salt '*' sklite.summary
"""

from __future__ import annotations

import datetime
import glob
import os
import re
import shutil
import socket
import ssl
import subprocess
import urllib.error
import urllib.request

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


def _pillar_get(key: str, default=None):
    """Read plain unmasked pillar values directly from __pillar__ (Salt 3008 masks pillar.get outside Jinja)."""
    cur = __pillar__
    for part in key.split(":"):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            return default
    return default if cur is None or cur == "" else cur


def _expected_services(roles: list[str]) -> list[str]:
    units: list[str] = ["salt-minion"]
    if not _is_container() and _pillar_get("chrony:enabled", True):
        units.append(_chrony_unit())
    if "salt" in roles:
        units.append("salt-master")
    if "etcd" in roles:
        units.append("etcd")
    if "kube-master" in roles:
        units.extend(["kube-apiserver", "kube-controller-manager", "kube-scheduler"])
    if "kube-minion" in roles:
        units.extend(["containerd", "kubelet", "kube-proxy"])
        lb_mode = _pillar_get("kubernetes:lookup:kube-apiserver:lb:mode", "local")
        if str(lb_mode).lower() == "local":
            units.append("kube-apiserver-lb")
    return units


def _http_probe(
    url: str,
    expect: str = "ok",
    timeout: float = 3.0,
    cafile: str | None = None,
    certfile: str | None = None,
    keyfile: str | None = None,
    insecure: bool = False,
) -> tuple[bool, str]:
    try:
        handlers: list[urllib.request.BaseHandler] = [urllib.request.ProxyHandler({})]
        if url.startswith("https://"):
            if insecure:
                ctx = ssl._create_unverified_context()
            else:
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                ctx.minimum_version = ssl.TLSVersion.TLSv1_2
                ctx.check_hostname = True
                ctx.verify_mode = ssl.CERT_REQUIRED
                # Python 3.13+ enables VERIFY_X509_STRICT by default, which rejects
                # Salt x509 leaf certs lacking optional AKI extensions.
                ctx.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
                if cafile:
                    ctx.load_verify_locations(cafile=cafile)
                if certfile and keyfile:
                    ctx.load_cert_chain(certfile=certfile, keyfile=keyfile)
            handlers.append(urllib.request.HTTPSHandler(context=ctx))
        opener = urllib.request.build_opener(*handlers)
        req = urllib.request.Request(url, method="GET")
        with opener.open(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace").strip()
            ok = resp.status == 200 and (not expect or expect in body)
            return ok, "" if ok else f"status={resp.status} body={body[:120]}"
    except Exception as exc:
        return False, f"{type(exc).__name__}: {exc}"


def _tcp_probe(host: str, port: int, timeout: float = 2.0) -> bool:
    try:
        with socket.create_connection((host, int(port)), timeout=timeout):
            return True
    except OSError:
        return False


def _disk_used_pct(path: str) -> float:
    usage = shutil.disk_usage(path)
    return round((usage.used / usage.total) * 100.0, 1) if usage.total else 0.0


def health(disk_max_pct: int = 85):
    """Inspect systemd services, functional L4/L7 health probes, and host invariants."""
    roles = list(__grains__.get("roles", []))
    services = {unit: _service_active(unit) for unit in _expected_services(roles)}

    swap_off = True
    if not _is_container():
        try:
            with open("/proc/swaps", "r", encoding="utf-8") as f:
                swap_off = len([line for line in f.read().splitlines()[1:] if line.strip()]) == 0
        except OSError:
            swap_off = True

    root_pct = _disk_used_pct("/")
    checks = {
        "swap_disabled": swap_off,
        "disk_root_ok": root_pct < float(disk_max_pct),
    }
    probes: dict[str, bool] = {}
    probe_errors: dict[str, str] = {}

    def _record_http(name: str, **kwargs) -> None:
        ok, err = _http_probe(**kwargs)
        probes[name] = ok
        if err:
            probe_errors[name] = err

    if "etcd" in roles:
        etcd_dir = _pillar_get("etcd:data_dir", "/var/lib/etcd")
        if os.path.isdir(etcd_dir):
            checks["disk_etcd_ok"] = _disk_used_pct(etcd_dir) < float(disk_max_pct)
        _record_http("etcd_health", url="http://127.0.0.1:2381/health", expect="true")

    if "kube-master" in roles:
        ca_file = _pillar_get("ssl:ca_file", "/etc/pki/trust/anchors/DevOps_CA.crt")
        cli_crt = _pillar_get("ssl:kubectl_crt", "/etc/pki/kubectl-client-cert.crt")
        cli_key = _pillar_get("ssl:kubectl_key", "/etc/pki/kubectl-client-cert.key")
        api_port = _pillar_get("kubernetes:lookup:kube-apiserver:apiserver_port", "6443")
        _record_http(
            "apiserver_livez",
            url=f"https://127.0.0.1:{api_port}/livez",
            expect="ok",
            cafile=ca_file,
            certfile=cli_crt,
            keyfile=cli_key,
        )
        _record_http(
            "controller_manager_healthz",
            url="https://127.0.0.1:10257/healthz",
            expect="ok",
            insecure=True,
        )
        _record_http(
            "scheduler_healthz",
            url="https://127.0.0.1:10259/healthz",
            expect="ok",
            insecure=True,
        )

    if "kube-minion" in roles:
        checks["br_netfilter_loaded"] = os.path.exists("/proc/sys/net/bridge/bridge-nf-call-iptables")
        _record_http("kubelet_healthz", url="http://127.0.0.1:10248/healthz", expect="ok")
        probes["containerd_socket"] = os.path.exists("/run/containerd/containerd.sock")
        lb_mode = str(_pillar_get("kubernetes:lookup:kube-apiserver:lb:mode", "local")).lower()
        if lb_mode == "local":
            lb_bind = _pillar_get("kubernetes:lookup:kube-apiserver:lb:bind_address", "127.0.0.1")
            lb_port = int(_pillar_get("kubernetes:lookup:kube-apiserver:lb:port", 16443))
            probes["apiserver_lb_tcp"] = _tcp_probe(lb_bind, lb_port)

    all_ok = all(services.values()) and all(checks.values()) and all(probes.values())
    result = {
        "healthy": all_ok,
        "node": __grains__.get("nodename", __grains__.get("id", "unknown")),
        "roles": roles,
        "services": services,
        "checks": checks,
        "probes": probes,
        "disk_root_pct": root_pct,
    }
    if probe_errors:
        result["probe_errors"] = probe_errors
    return result


def certs(warn_days: int = 90):
    """Audit X.509 certificates under /etc/pki/*.crt and the cluster CA anchor."""
    now = datetime.datetime.now(datetime.timezone.utc)
    results = {}
    overall = "OK"
    min_days: int | None = None

    paths = sorted(glob.glob("/etc/pki/*.crt"))
    ca_anchor = _pillar_get("ssl:ca_file", "/etc/pki/trust/anchors/DevOps_CA.crt")
    if os.path.isfile(ca_anchor) and ca_anchor not in paths:
        paths.append(ca_anchor)

    for path in paths:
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

        if min_days is None or days_left < min_days:
            min_days = days_left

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
        "min_days_left": min_days,
        "certificates": results,
    }


def _cmd_version(cmd: list[str]) -> str:
    if not os.path.exists(cmd[0]):
        return "missing"
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    out = (proc.stdout + "\n" + proc.stderr).strip()
    m = re.search(r"v?\d+\.\d+\.\d+", out)
    return m.group(0) if m else (out.splitlines()[0] if out else "unknown")


def drift():
    """Detect binary version drift against Pillar targets and stuck orchestration grains."""
    roles = list(__grains__.get("roles", []))
    target_k8s = str(_pillar_get("kubernetes:lookup:version", "")).lstrip("v")
    target_etcd = str(_pillar_get("etcd:version", "")).lstrip("v")
    target_ctrd = str(_pillar_get("containerd:version", "")).lstrip("v")

    checks: dict[str, dict[str, str]] = {}
    mismatches: list[str] = []

    def _compare(name: str, cmd: list[str], want: str) -> None:
        if not want:
            return
        got = _cmd_version(cmd).lstrip("v")
        checks[name] = {"running": got, "target": want}
        if got != want:
            mismatches.append(f"{name}: running={got} target={want}")

    if "etcd" in roles:
        _compare("etcd", ["/usr/local/bin/etcd", "--version"], target_etcd)
    if "kube-master" in roles:
        _compare("kube-apiserver", ["/usr/local/bin/kube-apiserver", "--version"], target_k8s)
        _compare("kube-controller-manager", ["/usr/local/bin/kube-controller-manager", "--version"], target_k8s)
        _compare("kube-scheduler", ["/usr/local/bin/kube-scheduler", "--version"], target_k8s)
    if "kube-minion" in roles:
        _compare("kubelet", ["/usr/local/bin/kubelet", "--version"], target_k8s)
        _compare("kube-proxy", ["/usr/local/bin/kube-proxy", "--version"], target_k8s)
        _compare("containerd", ["/usr/local/bin/containerd", "--version"], target_ctrd)

    stuck_flags = [
        flag
        for flag in ("bootstrap_in_progress", "update_in_progress", "removal_in_progress")
        if __grains__.get(flag)
    ]

    return {
        "drifted": bool(mismatches or stuck_flags),
        "node": __grains__.get("nodename", __grains__.get("id", "unknown")),
        "versions": checks,
        "mismatches": mismatches,
        "stuck_flags": stuck_flags,
    }


def summary():
    """Return a compact operational summary of this node."""
    netiface = __grains__.get("netiface") or _pillar_get("hw:netiface", "eth1")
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
        "kubernetes_version": _pillar_get("kubernetes:lookup:version", "unknown"),
        "bootstrap_complete": bool(__grains__.get("bootstrap_complete", False)),
    }
