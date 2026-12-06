#!/usr/bin/env python3
"""Render and semantically validate all Salt SLS states and Jinja templates offline."""

from __future__ import annotations

import copy
import json
import re
import sys
import tomllib
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import jinja2
import yaml

ROOT = Path(__file__).resolve().parent.parent


def deep_merge(base: dict[str, Any], override: dict[str, Any]) -> dict[str, Any]:
    out = copy.deepcopy(base)
    for k, v in override.items():
        out[k] = deep_merge(out[k], v) if isinstance(v, dict) and isinstance(out.get(k), dict) else copy.deepcopy(v)
    return out


def load_pillar() -> dict[str, Any]:
    pillar: dict[str, Any] = {}
    for p in sorted((ROOT / "salt/pillar/local").rglob("*.sls")):
        if p.name == "top.sls":
            continue
        data = yaml.safe_load(p.read_text(encoding="utf-8")) or {}
        if isinstance(data, dict):
            pillar = deep_merge(pillar, data)
    return pillar


def build_mine() -> dict[tuple[str, str], dict[str, Any]]:
    return {
        ("roles:ca", "ca.crt"): {"salt": {"/etc/pki/ca.crt": "-----BEGIN CERTIFICATE-----\nMOCK\n-----END CERTIFICATE-----\n"}},
        ("roles:ca", "ca.key"): {"salt": {"/etc/pki/ca.key": "-----BEGIN PRIVATE KEY-----\nMOCK\n-----END PRIVATE KEY-----\n"}},
        ("roles:ca", "sa.crt"): {"salt": {"/etc/pki/sa.crt": "-----BEGIN CERTIFICATE-----\nMOCK\n-----END CERTIFICATE-----\n"}},
        ("roles:ca", "sa.key"): {"salt": {"/etc/pki/sa.key": "-----BEGIN PRIVATE KEY-----\nMOCK\n-----END PRIVATE KEY-----\n"}},
        ("roles:ca", "encryption.key"): {"salt": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="},
        ("roles:ca", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
        ("roles:etcd", "network.ip_addrs"): {"salt": ["172.16.10.10"], "minion01": ["172.16.10.21"], "minion02": ["172.16.10.22"]},
        ("roles:kube-master", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
        ("roles:kube-minion", "network.ip_addrs"): {"minion01": ["172.16.10.21"], "minion02": ["172.16.10.22"]},
        ("roles:salt", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
        ("P@roles:(kube-master|kube-minion|etcd)", "network.ip_addrs"): {"salt": ["172.16.10.10"], "minion01": ["172.16.10.21"], "minion02": ["172.16.10.22"]},
        ("*", "network.ip_addrs"): {"salt": ["172.16.10.10"], "minion01": ["172.16.10.21"], "minion02": ["172.16.10.22"]},
    }


class MockSalt(dict):
    def __init__(self, pillar: dict[str, Any], grains: dict[str, Any], existing: set[str]):
        super().__init__()
        self._pillar, self._grains, self._existing, self._mine = pillar, grains, existing, build_mine()
        self.saltutil = SimpleNamespace(runner=lambda fn, **kw: self.mine_get(kw.get("tgt", ""), kw.get("fun", "")) if fn == "mine.get" else {})
        self.update({
            "pillar.get": self.pillar_get,
            "grains.get": lambda k, d="": self._grains.get(k, d),
            "file.file_exists": lambda p: p in self._existing,
            "file.directory_exists": lambda p: p in self._existing,
            "mine.get": self.mine_get,
            "saltutil.runner": lambda fn, **kw: self.mine_get(kw.get("tgt", ""), kw.get("fun", "")) if fn == "mine.get" else {},
            "network.ip_addrs": lambda *a, **kw: ["172.16.10.10"],
            "cmd.run": lambda *a, **kw: "",
        })

    def pillar_get(self, key: str, default: Any = "") -> Any:
        cur: Any = self._pillar
        for part in key.split(":"):
            if isinstance(cur, dict) and part in cur:
                cur = cur[part]
            else:
                return default
        return default if cur is None else cur

    def mine_get(self, tgt: str, fun: str, *a, **kw) -> dict[str, Any]:
        if (tgt, fun) in self._mine:
            return self._mine[(tgt, fun)]
        if fun == "nodename":
            return {"salt": "salt", "minion01": "minion01", "minion02": "minion02"}
        if fun == "grains.item":
            return {"salt": {"nodename": "salt"}, "minion01": {"nodename": "minion01"}, "minion02": {"nodename": "minion02"}}
        return self._mine.get(("*", fun), {})


def make_env(pillar: dict[str, Any], grains: dict[str, Any], existing: set[str]) -> jinja2.Environment:
    env = jinja2.Environment(
        loader=jinja2.FileSystemLoader([str(ROOT / "salt/formulas"), str(ROOT / "salt/states"), str(ROOT / "salt")]),
        extensions=["jinja2.ext.do"],
        undefined=jinja2.StrictUndefined,
    )
    env.filters["yaml"] = lambda v, flow=False: yaml.safe_dump(v, sort_keys=False, default_flow_style=bool(flow))
    env.filters["yaml_dquote"] = lambda v: json.dumps(str(v))
    env.filters["json"] = lambda v: json.dumps(v)
    env.globals.update({"pillar": pillar, "grains": grains, "salt": MockSalt(pillar, grains, existing), "saltenv": "local", "opts": {"id": grains["id"]}})
    return env


def resolve_salt_url(url: str) -> Path | None:
    rel = url[len("salt://"):].rstrip("/")
    for base in (ROOT / "salt/formulas", ROOT / "salt/states", ROOT / "salt"):
        if (base / rel).exists():
            return base / rel
    return None


def main() -> int:
    pillar = load_pillar()
    errors: list[str] = []

    base_grains = {
        "id": "salt", "nodename": "salt", "host": "salt", "fqdn": "salt.kubernetes.local",
        "domain": "kubernetes.local", "machine_id": "11111111111111111111111111111111",
        "netiface": "eth0", "ip4_interfaces": {"eth0": ["172.16.10.10"]},
        "roles": ["salt", "ca", "kube-master", "kube-minion", "etcd"],
        "kernelrelease": "6.8.0-generic", "num_cpus": 4, "cpu_model": "Mock CPU", "mem_total": 8192,
        "saltversion": "3008.6", "master": "salt", "bootstrap_complete": True, "oscodename": "noble",
    }
    profiles = [
        ("ubuntu-amd64", {**base_grains, "os": "Ubuntu", "os_family": "Debian", "osfullname": "Ubuntu", "osrelease": "24.04", "osarch": "amd64", "cpuarch": "x86_64"}),
        ("ubuntu-arm64", {**base_grains, "os": "Ubuntu", "os_family": "Debian", "osfullname": "Ubuntu", "osrelease": "24.04", "osarch": "arm64", "cpuarch": "aarch64"}),
        ("rocky9-amd64", {**base_grains, "os": "Rocky", "os_family": "RedHat", "osfullname": "Rocky Linux", "osrelease": "9.5", "osarch": "amd64", "cpuarch": "x86_64"}),
    ]

    sls_targets = sorted(
        [str(p.relative_to(ROOT / "salt/formulas")) for p in (ROOT / "salt/formulas").rglob("*.sls")]
        + [str(p.relative_to(ROOT / "salt/states")) for p in (ROOT / "salt/states").rglob("*.sls") if p.name != "top.sls"]
    )
    runtime_bins = {
        "salt://etcd/files/etcd-v3.5.36-linux-amd64.tar.gz", "salt://etcd/files/etcd-v3.5.36-linux-arm64.tar.gz",
        "salt://containerd/files/containerd-2.2.10-linux-amd64.tar.gz", "salt://containerd/files/containerd-2.2.10-linux-arm64.tar.gz",
        "salt://containerd/files/crictl-v1.32.0-linux-amd64.tar.gz", "salt://containerd/files/crictl-v1.32.0-linux-arm64.tar.gz",
        "salt://containerd/files/runc.amd64", "salt://containerd/files/runc.arm64",
        "salt://kube-cni/cni/files/cni-plugins-linux-amd64-v1.6.2.tgz", "salt://kube-cni/cni/files/cni-plugins-linux-arm64-v1.6.2.tgz",
        *(f"salt://{b}/files/{b}" for b in ("kube-apiserver", "kube-controller-manager", "kube-scheduler", "kubelet", "kube-proxy", "kubectl")),
    }

    yaml_tpls = [
        ("kube-apiserver/files/encryption-config.yaml.jinja", {}),
        ("kube-apiserver/files/audit-policy-minimal.yaml.jinja", {}),
        ("kubelet/files/kubelet-config.yaml.jinja", {}),
        ("kube-proxy/files/kube-proxy-config.yaml.jinja", {}),
        ("kube-config/files/kubeconfig.jinja", {"user": "admin", "client_certificate": "/etc/pki/kubectl-client-cert.crt", "client_key": "/etc/pki/kubectl-client-cert.key"}),
        ("kube-addons/rbac_kubelet.yaml.jinja", {}),
        ("kube-addons/coredns/manifests/coredns.yaml", {}),
    ]
    systemd_tpls = [
        "etcd/files/service.etcd.conf.jinja",
        "kube-apiserver/files/service.kube-apiserver.conf.jinja",
        "kube-controller-manager/files/service.kube-controller-manager.conf.jinja",
        "kube-scheduler/files/service.kube-scheduler.conf.jinja",
    ]
    other_tpls = [
        "etc-hosts/hosts.jinja", "etcd/files/etcd-backup.sh.jinja",
        "etcd/files/etcd-restore-verify.sh.jinja",
        "kube-apiserver-lb/files/kube-apiserver-lb.conf.jinja", "motd/motd.jinja",
    ]

    # Verify containerd config.toml
    try:
        cfg = tomllib.loads((ROOT / "salt/formulas/containerd/files/config.toml").read_text(encoding="utf-8"))
        assert cfg["version"] == 2 and cfg["plugins"]["io.containerd.grpc.v1.cri"]["containerd"]["runtimes"]["runc"]["options"]["SystemdCgroup"] is True
    except Exception as exc:
        errors.append(f"containerd config.toml invalid: {exc}")

    rendered_count = 0
    for pname, grains in profiles:
        env = make_env(pillar, grains, {"/run/systemd/resolve/resolv.conf"})

        for tpl in sls_targets:
            try:
                out = env.get_template(tpl).render(tpldir=tpl.split("/")[0])
                parsed = yaml.safe_load(out)
                rendered_count += 1
                if parsed is not None and not isinstance(parsed, dict):
                    errors.append(f"[{pname}] {tpl}: root is not a mapping")
                if isinstance(parsed, dict):
                    for sid, sdef in parsed.items():
                        if isinstance(sdef, dict) and isinstance(sdef.get("cmd.run"), list):
                            args = {k: v for item in sdef["cmd.run"] if isinstance(item, dict) for k, v in item.items()}
                            if "pipefail" in str(args.get("name", "")) and args.get("shell") != "/bin/bash":
                                errors.append(f"[{pname}] {tpl} ({sid}): pipefail without shell: /bin/bash")
                    if tpl == "orch/kubernetes.sls":
                        sids = set(parsed.keys())
                        for sid, sdef in parsed.items():
                            for mod_args in (sdef.values() if isinstance(sdef, dict) else ()):
                                for item in (mod_args if isinstance(mod_args, list) else ()):
                                    if isinstance(item, dict) and "require" in item:
                                        for req in item["require"]:
                                            if isinstance(req, dict):
                                                for tid in req.values():
                                                    if tid not in sids:
                                                        errors.append(f"[{pname}] {tpl} ({sid}): missing requisite {tid}")
                for m in re.findall(r"salt://[^\s'\",}]+", out):
                    url = m.rstrip("/")
                    if url not in runtime_bins and resolve_salt_url(url) is None:
                        errors.append(f"[{pname}] {tpl}: broken source URL {url}")
            except Exception as exc:
                errors.append(f"[{pname}] {tpl}: {exc}")

        # Validate rendered Salt master/minion configs & security invariants
        try:
            sm = yaml.safe_load(env.get_template("salt/master.sls").render(tpldir="salt"))
            mc_text = next(i["contents"] for i in sm["salt-master-config"]["file.managed"] if isinstance(i, dict) and "contents" in i)
            mc = yaml.safe_load(mc_text)
            assert mc["features"]["x509_v2"] is True and mc["open_mode"] is False and mc["auto_accept"] is False and mc["keep_jobs"] == 48
            assert pillar["salt"]["minion"]["master_alive_interval"] == 30
        except Exception as exc:
            errors.append(f"[{pname}] salt master/minion security check failed: {exc}")

        docs: dict[str, list[dict[str, Any]]] = {}
        for tpl, ctx in yaml_tpls:
            try:
                d = list(yaml.safe_load_all(env.get_template(tpl).render(**ctx)))
                assert d and all(isinstance(x, dict) for x in d)
                docs[tpl] = d
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{pname}] {tpl}: {exc}")

        try:
            enc = docs["kube-apiserver/files/encryption-config.yaml.jinja"][0]
            assert enc["kind"] == "EncryptionConfiguration" and "aesgcm" in enc["resources"][0]["providers"][0]
            assert enc["resources"][0]["providers"][0]["aesgcm"]["keys"][0]["secret"]
            assert docs["kube-apiserver/files/audit-policy-minimal.yaml.jinja"][0]["apiVersion"] == "audit.k8s.io/v1"
            klet = docs["kubelet/files/kubelet-config.yaml.jinja"][0]
            assert klet["cgroupDriver"] == "systemd" and klet["authorization"]["mode"] == "Webhook"
            assert klet["podPidsLimit"] == 4096 and klet["tlsMinVersion"] == "VersionTLS12"
            assert klet["evictionHard"]["memory.available"] == "200Mi" and klet["kubeReserved"]["memory"] == "256Mi"
            assert all(d["apiVersion"] == "rbac.authorization.k8s.io/v1" for d in docs["kube-addons/rbac_kubelet.yaml.jinja"])
            cdns = docs["kube-addons/coredns/manifests/coredns.yaml"]
            assert next(d for d in cdns if d["kind"] == "Service")["spec"]["clusterIP"] == klet["clusterDNS"][0]
            assert any(d["kind"] == "PodDisruptionBudget" for d in cdns)
            assert "podAntiAffinity" in next(d for d in cdns if d["kind"] == "Deployment")["spec"]["template"]["spec"]["affinity"]
            bridge = json.loads(env.get_template("kube-cni/bridge/files/10-bridge.conf.jinja").render())
            assert bridge["ipam"]["ranges"][0][0]["subnet"] == klet["podCIDR"]
            rendered_count += 1
        except Exception as exc:
            errors.append(f"[{pname}] Kubernetes manifest assertion failed: {exc}")

        for tpl in systemd_tpls:
            try:
                u = env.get_template(tpl).render()
                assert "[Unit]" in u and "[Service]" in u and "[Install]" in u and "ExecStart=" in u
                if tpl.endswith("service.kube-apiserver.conf.jinja"):
                    assert "api/all=true" not in u and "--apiserver-count=" in u and "--tls-min-version=VersionTLS12" in u and "OOMScoreAdjust=-999" in u
                if tpl.endswith("service.etcd.conf.jinja"):
                    assert "--quota-backend-bytes=8589934592" in u and "--enable-v2=false" in u and "OOMScoreAdjust=-999" in u
                if tpl.endswith(("service.kube-controller-manager.conf.jinja", "service.kube-scheduler.conf.jinja")):
                    assert "--bind-address=127.0.0.1" in u and "--tls-min-version=VersionTLS12" in u and "OOMScoreAdjust=-999" in u
                if tpl.endswith(("service.kubelet.conf.jinja", "service.kube-proxy.conf.jinja")):
                    assert "OOMScoreAdjust=-999" in u and "LimitNOFILE=1048576" in u
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{pname}] {tpl}: {exc}")

        for tpl in other_tpls:
            try:
                out = env.get_template(tpl).render()
                assert out.strip()
                if tpl.endswith("kube-apiserver-lb.conf.jinja"):
                    assert "bind 127.0.0.1:16443" in out and "option tcp-check" in out and "172.16.10.10:6443 check" in out
                if tpl == "motd/motd.jinja":
                    for tok in ("SALT-KUBE-LITE", "[Node]", "[Cluster]", "[Quick Ops]", "sklite.health"):
                        assert tok in out
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{pname}] {tpl}: {exc}")

        # Day-2 add-node/remove-node + IPVS mode checks
        try:
            d2 = copy.deepcopy(pillar); d2["node"] = "minion03"
            d2_env = make_env(d2, grains, {"/etc/pki/ca.crt"})
            for o in ("orch/add-node.sls", "orch/remove-node.sls"):
                doc = yaml.safe_load(d2_env.get_template(o).render(tpldir="orch"))
                assert isinstance(doc, dict) and doc and "missing-node-pillar" not in doc
                rendered_count += 1
            ipvs = copy.deepcopy(pillar); ipvs["kubernetes"]["lookup"]["kube-proxy"]["mode"] = "ipvs"
            kp = yaml.safe_load(make_env(ipvs, grains, {"/etc/pki/ca.crt"}).get_template("kube-proxy/files/kube-proxy-config.yaml.jinja").render())
            assert kp["mode"] == "ipvs" and kp["ipvs"]["strictARP"] is True
            rendered_count += 1
        except Exception as exc:
            errors.append(f"[{pname}] Day-2/IPVS check failed: {exc}")

    # Cold bootstrap safety with empty Salt mine
    cold = make_env(pillar, profiles[0][1], set())
    cold.globals["salt"]._mine = {("roles:ca", k): {"salt": "" if k == "encryption.key" else {}} for k in ("ca.crt", "ca.key", "sa.crt", "sa.key", "encryption.key")}
    for tpl in ("caserver/init.sls", "caserver/ca-cert.sls", "kube-apiserver/get-serviceaccount-key.sls", "kube-apiserver/files/encryption-config.yaml.jinja"):
        try:
            yaml.safe_load(cold.get_template(tpl).render(tpldir=tpl.split("/")[0]))
            rendered_count += 1
        except Exception as exc:
            errors.append(f"[cold-bootstrap] {tpl}: {exc}")

    if errors:
        print(f"RENDER VALIDATION FAILED ({len(errors)} errors):\n  - " + "\n  - ".join(errors), file=sys.stderr)
        return 1
    print(f"RENDER VALIDATION PASSED: {rendered_count} templates rendered & semantically verified across {len(profiles)} OS/arch profiles + cold bootstrap!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
