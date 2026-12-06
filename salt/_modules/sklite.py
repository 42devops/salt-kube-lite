"""Salt execution module for salt-kube-lite SRE health, cert, drift, and summary checks."""

from __future__ import annotations

import datetime
import glob
import os
import re
import shutil
import socket
import ssl
import subprocess
import urllib.request

__virtualname__ = "sklite"


def __virtual__():
    return __virtualname__


def _pillar_get(key: str, default=None):
    """Read unmasked pillar values directly (Salt 3008 masks pillar.get outside Jinja)."""
    cur = __pillar__
    for part in key.split(":"):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            return default
    return default if cur in (None, "") else cur


def _is_container() -> bool:
    return (
        __grains__.get("virtual", "") in ("container", "lxc", "docker", "podman")
        or __grains__.get("virtual_subtype", "") in ("Docker", "Podman", "LXC")
        or os.path.exists("/run/.containerenv")
        or os.path.exists("/.dockerenv")
    )


def _service_active(unit: str) -> bool:
    return subprocess.run(
        ["systemctl", "is-active", "--quiet", unit],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
    ).returncode == 0


def _http_probe(url: str, expect: str = "ok", cafile: str | None = None,
                certfile: str | None = None, keyfile: str | None = None,
                insecure: bool = False) -> tuple[bool, str]:
    try:
        handlers: list[urllib.request.BaseHandler] = [urllib.request.ProxyHandler({})]
        if url.startswith("https://"):
            if insecure:
                ctx = ssl._create_unverified_context()
            else:
                ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                ctx.minimum_version = ssl.TLSVersion.TLSv1_2
                # Python 3.13+ enables VERIFY_X509_STRICT, rejecting Salt x509 leaf certs without AKI.
                ctx.verify_flags &= ~getattr(ssl, "VERIFY_X509_STRICT", 0)
                if cafile:
                    ctx.load_verify_locations(cafile=cafile)
                if certfile and keyfile:
                    ctx.load_cert_chain(certfile=certfile, keyfile=keyfile)
            handlers.append(urllib.request.HTTPSHandler(context=ctx))
        with urllib.request.build_opener(*handlers).open(url, timeout=3.0) as resp:
            body = resp.read().decode("utf-8", errors="replace").strip()
            ok = resp.status == 200 and (not expect or expect in body)
            return ok, "" if ok else f"status={resp.status} body={body[:120]}"
    except Exception as exc:
        return False, f"{type(exc).__name__}: {exc}"


def _tcp_probe(host: str, port: int) -> bool:
    try:
        with socket.create_connection((host, int(port)), timeout=2.0):
            return True
    except OSError:
        return False


def _disk_used_pct(path: str) -> float:
    u = shutil.disk_usage(path)
    return round((u.used / u.total) * 100.0, 1) if u.total else 0.0


def _node_name() -> str:
    return __grains__.get("nodename", __grains__.get("id", "unknown"))


def health(disk_max_pct: int = 85):
    """Inspect systemd services, L4/L7 health probes, and host invariants."""
    roles = list(__grains__.get("roles", []))
    lb_local = str(_pillar_get("kubernetes:lookup:kube-apiserver:lb:mode", "local")).lower() == "local"
    units = ["salt-minion"]
    if not _is_container() and _pillar_get("chrony:enabled", True):
        units.append("chrony" if __grains__.get("os_family") == "Debian" else "chronyd")
    if "salt" in roles:
        units.append("salt-master")
    if "etcd" in roles:
        units.append("etcd")
    if "kube-master" in roles:
        units.extend(["kube-apiserver", "kube-controller-manager", "kube-scheduler"])
    if "kube-minion" in roles:
        units.extend(["containerd", "kubelet", "kube-proxy"] + (["kube-apiserver-lb"] if lb_local else []))

    services = {u: _service_active(u) for u in units}
    swap_off = True
    if not _is_container() and os.path.exists("/proc/swaps"):
        with open("/proc/swaps", encoding="utf-8") as f:
            swap_off = not any(line.strip() for line in f.read().splitlines()[1:])

    root_pct = _disk_used_pct("/")
    checks = {"swap_disabled": swap_off, "disk_root_ok": root_pct < float(disk_max_pct)}
    probes: dict[str, bool] = {}
    probe_errors: dict[str, str] = {}

    def record(name: str, **kw) -> None:
        ok, err = _http_probe(**kw)
        probes[name] = ok
        if err:
            probe_errors[name] = err

    if "etcd" in roles:
        etcd_dir = _pillar_get("etcd:data_dir", "/var/lib/etcd")
        if os.path.isdir(etcd_dir):
            checks["disk_etcd_ok"] = _disk_used_pct(etcd_dir) < float(disk_max_pct)
        record("etcd_health", url="http://127.0.0.1:2381/health", expect="true")

    if "kube-master" in roles:
        api_port = _pillar_get("kubernetes:lookup:kube-apiserver:apiserver_port", "6443")
        record("apiserver_livez", url=f"https://127.0.0.1:{api_port}/livez",
               cafile=_pillar_get("ssl:ca_file", "/etc/pki/trust/anchors/DevOps_CA.crt"),
               certfile=_pillar_get("ssl:kubectl_crt", "/etc/pki/kubectl-client-cert.crt"),
               keyfile=_pillar_get("ssl:kubectl_key", "/etc/pki/kubectl-client-cert.key"))
        record("controller_manager_healthz", url="https://127.0.0.1:10257/healthz", insecure=True)
        record("scheduler_healthz", url="https://127.0.0.1:10259/healthz", insecure=True)

    if "kube-minion" in roles:
        checks["br_netfilter_loaded"] = os.path.exists("/proc/sys/net/bridge/bridge-nf-call-iptables")
        record("kubelet_healthz", url="http://127.0.0.1:10248/healthz")
        probes["containerd_socket"] = os.path.exists("/run/containerd/containerd.sock")
        if lb_local:
            probes["apiserver_lb_tcp"] = _tcp_probe(
                _pillar_get("kubernetes:lookup:kube-apiserver:lb:bind_address", "127.0.0.1"),
                int(_pillar_get("kubernetes:lookup:kube-apiserver:lb:port", 16443)),
            )

    res = {
        "healthy": all(services.values()) and all(checks.values()) and all(probes.values()),
        "node": _node_name(), "roles": roles, "services": services,
        "checks": checks, "probes": probes, "disk_root_pct": root_pct,
    }
    if probe_errors:
        res["probe_errors"] = probe_errors
    return res


def certs(warn_days: int = 90):
    """Audit X.509 certificates under /etc/pki/*.crt and the cluster CA anchor."""
    now = datetime.datetime.now(datetime.timezone.utc)
    paths = sorted(glob.glob("/etc/pki/*.crt"))
    ca_anchor = _pillar_get("ssl:ca_file", "/etc/pki/trust/anchors/DevOps_CA.crt")
    if os.path.isfile(ca_anchor) and ca_anchor not in paths:
        paths.append(ca_anchor)

    results, overall, min_days = {}, "OK", None
    for path in paths:
        name = os.path.basename(path)
        proc = subprocess.run(["openssl", "x509", "-noout", "-enddate", "-subject", "-in", path],
                              capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            results[name] = {"status": "ERROR", "error": proc.stderr.strip()}
            overall = "ERROR"
            continue
        kv = dict(line.split("=", 1) for line in proc.stdout.splitlines() if "=" in line)
        not_after = kv.get("notAfter", "").strip()
        try:
            days = (datetime.datetime.strptime(not_after, "%b %d %H:%M:%S %Y %Z").replace(tzinfo=datetime.timezone.utc) - now).days
        except ValueError:
            results[name] = {"status": "ERROR", "not_after": not_after, "subject": kv.get("subject", "").strip()}
            overall = "ERROR"
            continue
        min_days = days if min_days is None else min(min_days, days)
        status = "EXPIRED" if days <= 0 else ("EXPIRING" if days <= int(warn_days) else "OK")
        if status == "EXPIRED" or (status == "EXPIRING" and overall == "OK"):
            overall = status
        results[name] = {"status": status, "days_left": days, "not_after": not_after, "subject": kv.get("subject", "").strip()}

    return {"status": overall, "warn_days": int(warn_days), "count": len(results),
            "min_days_left": min_days, "certificates": results}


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
    k8s = str(_pillar_get("kubernetes:lookup:version", "")).lstrip("v")
    targets: list[tuple[str, str]] = []
    if "etcd" in roles:
        targets.append(("etcd", str(_pillar_get("etcd:version", "")).lstrip("v")))
    if "kube-master" in roles:
        targets.extend([(b, k8s) for b in ("kube-apiserver", "kube-controller-manager", "kube-scheduler")])
    if "kube-minion" in roles:
        targets.extend([("kubelet", k8s), ("kube-proxy", k8s), ("containerd", str(_pillar_get("containerd:version", "")).lstrip("v"))])

    checks, mismatches = {}, []
    for name, want in targets:
        if not want:
            continue
        got = _cmd_version([f"/usr/local/bin/{name}", "--version"]).lstrip("v")
        checks[name] = {"running": got, "target": want}
        if got != want:
            mismatches.append(f"{name}: running={got} target={want}")

    stuck = [f for f in ("bootstrap_in_progress", "update_in_progress", "removal_in_progress") if __grains__.get(f)]
    return {"drifted": bool(mismatches or stuck), "node": _node_name(),
            "versions": checks, "mismatches": mismatches, "stuck_flags": stuck}


def enforce(mode: str = "safe", test: bool = False):
    """Guarded continuous enforcement: 'safe' heals baseline host states; 'full' checks/applies highstate."""
    if mode not in ("safe", "full"):
        raise ValueError(f"Unsupported mode {mode!r}; use 'safe' or 'full'")

    locks = [f for f in ("bootstrap_in_progress", "update_in_progress", "removal_in_progress") if __grains__.get(f)]
    if not __grains__.get("bootstrap_complete") or locks:
        reason = f"active orchestration lock(s): {', '.join(locks)}" if locks else "bootstrap_complete is not set"
        return {"node": _node_name(), "mode": mode, "test": bool(test), "skipped": True, "reason": reason}

    roles = list(__grains__.get("roles", []))
    if mode == "safe":
        mods = ["sysctl", "etc-hosts", "chrony", "motd"] + (["swap.disable"] if "kube-minion" in roles else [])
        raw = __salt__["state.sls"](",".join(mods), test=bool(test))
    else:
        raw = __salt__["state.highstate"](test=bool(test))

    if not isinstance(raw, dict):
        return {"node": _node_name(), "mode": mode, "test": bool(test), "skipped": False,
                "drifted": True, "changed_count": 0, "failed_count": 1, "errors": [str(raw)]}

    changed, failed = [], []
    for state_key, info in raw.items():
        if not isinstance(info, dict):
            continue
        res = info.get("result")
        sid = info.get("__id__") or state_key
        if res is False:
            failed.append({"id": sid, "sls": info.get("__sls__", ""), "comment": str(info.get("comment", ""))[:200]})
        elif res is None or bool(info.get("changes")):
            changed.append({"id": sid, "sls": info.get("__sls__", ""), "changes": info.get("changes", {})})

    return {
        "node": _node_name(), "mode": mode, "test": bool(test), "skipped": False,
        "drifted": bool(changed or failed), "changed_count": len(changed), "failed_count": len(failed),
        "changes": changed, "failed": failed,
    }


def summary():
    """Return a compact operational summary of this node."""
    netiface = __grains__.get("netiface") or _pillar_get("hw:netiface", "eth1")
    addrs = __grains__.get("ip4_interfaces", {}).get(netiface, [])
    return {
        "node": _node_name(), "ip": addrs[0] if addrs else "unknown", "netiface": netiface,
        "roles": list(__grains__.get("roles", [])),
        "os": f"{__grains__.get('osfullname', '')} {__grains__.get('osrelease', '')}".strip(),
        "kernel": __grains__.get("kernelrelease", ""), "cpus": __grains__.get("num_cpus", 0),
        "mem_mb": __grains__.get("mem_total", 0), "root_free_gb": round(shutil.disk_usage("/").free / (1024**3), 1),
        "kubernetes_version": _pillar_get("kubernetes:lookup:version", "unknown"),
        "bootstrap_complete": bool(__grains__.get("bootstrap_complete", False)),
    }
