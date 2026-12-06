#!/usr/bin/env python3
"""Render Salt SLS and Jinja templates with realistic cluster context and validate outputs."""

from __future__ import annotations

import copy
import ipaddress
import json
import os
import re
import sys
import tomllib
from pathlib import Path
from types import SimpleNamespace
from typing import Any

import jinja2
from jinja2 import nodes as jinja_nodes
from jinja2.ext import Extension
import yaml

ROOT = Path(__file__).resolve().parent.parent


def deep_merge(base: dict[str, Any], extra: dict[str, Any]) -> dict[str, Any]:
    out = dict(base)
    for k, v in extra.items():
        if isinstance(v, dict) and isinstance(out.get(k), dict):
            out[k] = deep_merge(out[k], v)
        else:
            out[k] = v
    return out


def load_pillar() -> dict[str, Any]:
    pillar: dict[str, Any] = {}
    pillar_files = [
        "salt/pillar/local/common/init.sls",
        "salt/pillar/local/common/packages_ubuntu.sls",
        "salt/pillar/local/containerd/init.sls",
        "salt/pillar/local/etcd/init.sls",
        "salt/pillar/local/kube/ca-cert.sls",
        "salt/pillar/local/kube/ca.sls",
        "salt/pillar/local/kube/params.sls",
        "salt/pillar/local/salt/beacons.sls",
        "salt/pillar/local/salt/master.sls",
        "salt/pillar/local/salt/mine.sls",
        "salt/pillar/local/salt/minion.sls",
        "salt/pillar/local/salt/salt.sls",
        "salt/pillar/local/salt/schedule.sls",
    ]
    for rel in pillar_files:
        data = yaml.safe_load((ROOT / rel).read_text(encoding="utf-8")) or {}
        pillar = deep_merge(pillar, data)
    return pillar


def traverse(data: dict[str, Any], key: str, default: Any = "") -> Any:
    cur: Any = data
    for part in key.split(":"):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        else:
            return default
    return cur


class AttrDict(dict):
    def __getattr__(self, name: str) -> Any:
        try:
            return self[name]
        except KeyError as exc:
            raise AttributeError(name) from exc


class MockSalt(dict):
    def __init__(self, pillar: dict[str, Any], grains: dict[str, Any], existing_files: set[str]):
        super().__init__()
        self._pillar = pillar
        self._grains = grains
        self._existing_files = existing_files

        ca_pem = "-----BEGIN CERTIFICATE-----\nMIIFAKECA\n-----END CERTIFICATE-----\n"
        key_pem = "-----BEGIN PRIVATE KEY-----\nMIIFAKEKEY\n-----END PRIVATE KEY-----\n"
        self._mine = {
            ("roles:ca", "ca.crt"): {"salt": {"/etc/pki/ca.crt": ca_pem}},
            ("roles:ca", "ca.key"): {"salt": {"/etc/pki/ca.key": key_pem}},
            ("roles:ca", "sa.crt"): {"salt": {"/etc/pki/sa.crt": ca_pem}},
            ("roles:ca", "sa.key"): {"salt": {"/etc/pki/sa.key": key_pem}},
            ("roles:ca", "encryption.key"): {"salt": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="},
            ("roles:etcd", "network.ip_addrs"): {
                "salt": ["172.16.10.10"],
                "minion01": ["172.16.10.21"],
                "minion02": ["172.16.10.22"],
            },
            ("roles:kube-minion", "network.ip_addrs"): {
                "minion01": ["172.16.10.21"],
                "minion02": ["172.16.10.22"],
            },
            ("roles:kube-master", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
            ("G@roles:salt", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
            ("G@roles:kube-master", "network.ip_addrs"): {"salt": ["172.16.10.10"]},
            ("G@roles:kube-minion", "network.ip_addrs"): {
                "minion01": ["172.16.10.21"],
                "minion02": ["172.16.10.22"],
            },
            ("P@roles:(kube-master|kube-minion|etcd)", "network.ip_addrs"): {
                "salt": ["172.16.10.10"],
                "minion01": ["172.16.10.21"],
                "minion02": ["172.16.10.22"],
            },
        }

        self["pillar.get"] = self.pillar_get
        self["grains.get"] = self.grains_get
        self["grains.filter_by"] = self.grains_filter_by
        self["defaults.merge"] = self.defaults_merge
        self["mine.get"] = self.mine_get
        self["file.file_exists"] = self.file_exists
        self["file.directory_exists"] = self.directory_exists
        self["caasp_pillar.get"] = self.caasp_pillar_get
        self["caasp_filters.is_ip"] = self.is_ip
        self["config.get"] = self.pillar_get
        self["cmd.run"] = lambda cmd: ""
        self["saltutil.runner"] = self.saltutil_runner

        self.caasp_pillar = SimpleNamespace(get=self.caasp_pillar_get)
        self.config = SimpleNamespace(get=self.pillar_get)
        self.saltutil = SimpleNamespace(runner=self.saltutil_runner)

    def saltutil_runner(self, name: str, **kwargs: Any) -> Any:
        if name == "mine.get":
            return self.mine_get(kwargs.get("tgt", "*"), kwargs.get("fun", ""), kwargs.get("tgt_type", "glob"))
        return {}

    def pillar_get(self, key: str, default: Any = "", merge: bool = False) -> Any:
        val = traverse(self._pillar, key, None)
        if val is None:
            return default
        if merge and isinstance(default, dict) and isinstance(val, dict):
            return deep_merge(default, val)
        return val

    def caasp_pillar_get(self, key: str, default: Any = "") -> Any:
        res = traverse(self._pillar, key, None)
        if res is None:
            res = default
        if isinstance(res, str):
            try:
                return int(res)
            except ValueError:
                pass
            if res.lower() in ("true", "yes", "on"):
                return True
            if res.lower() in ("false", "no", "off"):
                return False
        return res

    def grains_get(self, key: str, default: Any = "") -> Any:
        return traverse(self._grains, key, default)

    def grains_filter_by(self, lookup_dict: dict[str, Any], grain: str = "os_family") -> Any:
        gval = self._grains.get(grain)
        return lookup_dict.get(gval, {})

    def defaults_merge(self, target: dict[str, Any], source: dict[str, Any]) -> dict[str, Any]:
        for k, v in (source or {}).items():
            if isinstance(v, dict) and isinstance(target.get(k), dict):
                self.defaults_merge(target[k], v)
            else:
                target[k] = v
        return target

    def mine_get(self, tgt: str, fun: str, tgt_type: str = "glob") -> dict[str, Any]:
        return self._mine.get((tgt, fun), {})

    def file_exists(self, path: str) -> bool:
        return path in self._existing_files

    def directory_exists(self, path: str) -> bool:
        return False

    def is_ip(self, val: str) -> bool:
        try:
            ipaddress.ip_address(val)
            return True
        except ValueError:
            return False


class SaltYamlImportExtension(Extension):
    tags = {"import_yaml"}

    def parse(self, parser: jinja2.parser.Parser) -> jinja_nodes.Node:
        lineno = next(parser.stream).lineno
        tpl_expr = parser.parse_expression()
        parser.stream.expect("name:as")
        target = parser.parse_assign_target()
        call = self.call_method("_load_yaml", [tpl_expr])
        return jinja_nodes.Assign(target, call, lineno=lineno)

    def _load_yaml(self, template_name: str) -> Any:
        tpl = self.environment.get_template(template_name)
        rendered = tpl.render(**self.environment.globals)
        return yaml.safe_load(rendered) or {}


def make_env(pillar: dict[str, Any], grains: dict[str, Any], existing_files: set[str]) -> jinja2.Environment:
    search_paths = [
        str(ROOT / "salt"),
        str(ROOT / "salt" / "states"),
        str(ROOT / "salt" / "states" / "roles"),
        str(ROOT / "salt" / "formulas"),
    ]
    env = jinja2.Environment(
        loader=jinja2.FileSystemLoader(search_paths),
        extensions=["jinja2.ext.do", SaltYamlImportExtension],
    )
    env.filters["yaml_dquote"] = lambda v: json.dumps(str(v))
    env.filters["yaml_encode"] = lambda v: json.dumps(v)
    env.filters["json"] = lambda v: json.dumps(v)
    env.filters["yaml"] = lambda v, flow=False: yaml.safe_dump(v, default_flow_style=flow).strip()
    env.filters["load_yaml"] = lambda v: yaml.safe_load(v)
    env.filters["d"] = lambda v, default="": default if isinstance(v, jinja2.Undefined) else v

    salt_mock = MockSalt(pillar, grains, existing_files)
    env.globals.update(
        pillar=pillar,
        grains=AttrDict(grains),
        salt=salt_mock,
        saltenv="local",
        tpldir="salt",
    )
    return env


def resolve_salt_url(url: str) -> Path | None:
    rel = url[len("salt://") :]
    for base in (ROOT / "salt" / "formulas", ROOT / "salt" / "states", ROOT / "salt" / "states" / "roles"):
        cand = base / rel
        if cand.exists():
            return cand
    return None


def main() -> int:
    pillar = load_pillar()
    errors: list[str] = []

    # Dynamic binary sources populated by `make download` + `make all`
    runtime_binary_sources = {
        "salt://kube-apiserver/files/kube-apiserver",
        "salt://kube-controller-manager/files/kube-controller-manager",
        "salt://kube-scheduler/files/kube-scheduler",
        "salt://kubectl/files/kubectl",
        "salt://kube-proxy/files/kube-proxy",
        "salt://kubelet/files/kubelet",
        "salt://etcd/files/etcd-v3.5.36-linux-amd64.tar.gz",
        "salt://etcd/files/etcd-v3.5.36-linux-arm64.tar.gz",
        "salt://containerd/files/containerd-2.2.10-linux-amd64.tar.gz",
        "salt://containerd/files/containerd-2.2.10-linux-arm64.tar.gz",
        "salt://containerd/files/crictl-v1.32.0-linux-amd64.tar.gz",
        "salt://containerd/files/crictl-v1.32.0-linux-arm64.tar.gz",
        "salt://containerd/files/runc.amd64",
        "salt://containerd/files/runc.arm64",
        "salt://kube-cni/cni/files/cni-plugins-linux-amd64-v1.6.2.tgz",
        "salt://kube-cni/cni/files/cni-plugins-linux-arm64-v1.6.2.tgz",
    }

    sls_targets = [
        "formulas/caserver/init.sls",
        "formulas/caserver/initca.sls",
        "formulas/caserver/ca-cert.sls",
        "formulas/caserver/generate-serviceaccount-key.sls",
        "formulas/caserver/generate-encryption-key.sls",
        "formulas/cert/init.sls",
        "formulas/cert/require.sls",
        "formulas/etcd/init.sls",
        "formulas/etcd/install.sls",
        "formulas/etcd/configure.sls",
        "formulas/etcd/backup.sls",
        "formulas/etcd/setting_networks.sls",
        "formulas/chrony/init.sls",
        "formulas/kube-monitoring/init.sls",
        "formulas/containerd/init.sls",
        "formulas/containerd/install.sls",
        "formulas/containerd/configure.sls",
        "formulas/kube-apiserver/init.sls",
        "formulas/kube-apiserver/install.sls",
        "formulas/kube-apiserver/get-serviceaccount-key.sls",
        "formulas/kube-apiserver-lb/init.sls",
        "formulas/kube-apiserver-lb/install.sls",
        "formulas/kube-apiserver-lb/configure.sls",
        "formulas/kube-controller-manager/init.sls",
        "formulas/kube-controller-manager/install.sls",
        "formulas/kube-scheduler/init.sls",
        "formulas/kube-scheduler/install.sls",
        "formulas/kube-config/init.sls",
        "formulas/kubectl/init.sls",
        "formulas/kubelet/init.sls",
        "formulas/kubelet/install.sls",
        "formulas/kubelet/configure-labels.sls",
        "formulas/kubelet/configure-taints.sls",
        "formulas/kube-proxy/init.sls",
        "formulas/kube-proxy/install.sls",
        "formulas/kube-cni/init.sls",
        "formulas/kube-cni/cni/init.sls",
        "formulas/kube-cni/bridge/init.sls",
        "formulas/kube-cni/bridge/routes.sls",
        "formulas/kube-cni/cilium/install.sls",
        "formulas/kube-addons/init.sls",
        "formulas/kube-addons/coredns/init.sls",
        "formulas/kube-addons/coredns/deployment-wait.sls",
        "formulas/swap/disable.sls",
        "formulas/packages/init.sls",
        "formulas/sysctl/init.sls",
        "formulas/motd/init.sls",
        "formulas/salt/init.sls",
        "formulas/salt/master.sls",
        "formulas/salt/minion.sls",
        "formulas/salt/pin.sls",
        "formulas/salt/pkgrepo.sls",
        "salt/states/roles/common/init.sls",
        "salt/states/roles/kube-master/init.sls",
        "salt/states/roles/kube-minion/init.sls",
        "salt/states/roles/etcd-cluster/init.sls",
        "salt/states/orch/kubernetes.sls",
        "salt/states/orch/upgrade.sls",
        "salt/states/orch/rotate-certs.sls",
        "salt/states/orch/rotate-encryption-key.sls",
        "salt/states/orch/add-node.sls",
        "salt/states/orch/remove-node.sls",
        "salt/states/orch/update-etc-hosts.sls",
    ]

    yaml_templates = [
        ("formulas/kube-apiserver/files/encryption-config.yaml.jinja", {}),
        ("formulas/kube-apiserver/files/audit-policy-minimal.yaml.jinja", {}),
        ("formulas/kube-scheduler/files/kube-scheduler.yaml.jinja", {}),
        ("formulas/kubelet/files/kubelet-config.yaml.jinja", {}),
        ("formulas/kube-proxy/files/kube-proxy-config.yaml.jinja", {}),
        ("formulas/kube-addons/rbac_kubelet.yaml.jinja", {}),
        ("formulas/kube-addons/coredns/manifests/coredns.yaml", {}),
        ("formulas/kube-monitoring/files/prometheus-scrape.yaml.jinja", {}),
        ("formulas/kube-monitoring/files/k8s-alerts.yaml.jinja", {}),
        (
            "formulas/kube-config/files/kubeconfig.jinja",
            {
                "user": "admin",
                "client_certificate": "/etc/pki/kubectl-client-cert.crt",
                "client_key": "/etc/pki/kubectl-client-cert.key",
            },
        ),
    ]

    json_templates = [
        "formulas/kube-cni/bridge/files/10-bridge.conf.jinja",
        "formulas/kube-cni/bridge/files/99-loopback.conf",
    ]

    systemd_templates = [
        "formulas/etcd/files/service.etcd.conf.jinja",
        "formulas/etcd/files/etcd-defrag.service.jinja",
        "formulas/etcd/files/etcd-backup.service.jinja",
        "formulas/containerd/files/containerd.service",
        "formulas/kube-apiserver/files/service.kube-apiserver.conf.jinja",
        "formulas/kube-apiserver-lb/files/kube-apiserver-lb.service.jinja",
        "formulas/kube-controller-manager/files/service.kube-controller-manager.conf.jinja",
        "formulas/kube-scheduler/files/service.kube-scheduler.conf.jinja",
        "formulas/kubelet/files/service.kubelet.conf.jinja",
        "formulas/kube-proxy/files/service.kube-proxy.conf.jinja",
    ]

    other_templates = [
        "formulas/etc-hosts/hosts.jinja",
        "formulas/etcd/files/etcdctl.conf.jinja",
        "formulas/etcd/files/etcd-defrag.timer.jinja",
        "formulas/etcd/files/etcd-backup.timer.jinja",
        "formulas/etcd/files/etcd-backup.sh.jinja",
        "formulas/etcd/files/etcd-restore-verify.sh.jinja",
        "formulas/chrony/files/chrony.conf.jinja",
        "formulas/kube-apiserver-lb/files/kube-apiserver-lb.conf.jinja",
        "formulas/motd/motd.jinja",
    ]

    profiles = [
        {
            "name": "master-amd64",
            "grains": {
                "id": "salt",
                "nodename": "salt",
                "localhost": "salt",
                "machine_id": "11111111111111111111111111111111",
                "os": "Ubuntu",
                "os_family": "Debian",
                "osfullname": "Ubuntu",
                "osrelease": "24.04",
                "osmajorrelease": "24",
                "oscodename": "noble",
                "osarch": "amd64",
                "kernel": "Linux",
                "kernelrelease": "6.8.0-generic",
                "mem_total": 4096,
                "num_cpus": 2,
                "cpu_model": "x86_64",
                "saltversion": "3008.5",
                "saltversioninfo": [3008, 5],
                "netiface": "eth1",
                "ip4_interfaces": {"eth1": ["172.16.10.10"]},
                "roles": ["salt", "ca", "kube-master", "etcd"],
            },
        },
        {
            "name": "worker-arm64",
            "grains": {
                "id": "minion01",
                "nodename": "minion01",
                "localhost": "minion01",
                "machine_id": "22222222222222222222222222222222",
                "os": "Ubuntu",
                "os_family": "Debian",
                "osfullname": "Ubuntu",
                "osrelease": "24.04",
                "osmajorrelease": "24",
                "oscodename": "noble",
                "osarch": "arm64",
                "kernel": "Linux",
                "kernelrelease": "6.8.0-generic",
                "mem_total": 2048,
                "num_cpus": 2,
                "cpu_model": "aarch64",
                "saltversion": "3008.5",
                "saltversioninfo": [3008, 5],
                "netiface": "enp0s8",
                "ip4_interfaces": {"enp0s8": ["172.16.10.21"]},
                "roles": ["kube-minion", "etcd"],
            },
        },
        {
            "name": "rocky-x86_64",
            "grains": {
                "id": "minion02",
                "nodename": "minion02",
                "localhost": "minion02",
                "machine_id": "33333333333333333333333333333333",
                "os": "Rocky",
                "os_family": "RedHat",
                "osfullname": "Rocky Linux",
                "osrelease": "9.4",
                "osmajorrelease": "9",
                "oscodename": "",
                "osarch": "x86_64",
                "kernel": "Linux",
                "kernelrelease": "5.14.0",
                "mem_total": 2048,
                "num_cpus": 2,
                "cpu_model": "x86_64",
                "saltversion": "3008.5",
                "saltversioninfo": [3008, 5],
                "netiface": "ens192",
                "ip4_interfaces": {"ens192": ["172.16.10.22"]},
                "roles": ["kube-minion", "etcd"],
            },
        },
    ]

    # Validate static TOML
    try:
        cfg = tomllib.loads((ROOT / "salt/formulas/containerd/files/config.toml").read_text(encoding="utf-8"))
        assert cfg.get("version") == 2, f"Expected containerd config version 2, got {cfg.get('version')}"
        cri = cfg["plugins"]["io.containerd.grpc.v1.cri"]
        assert cri["containerd"]["runtimes"]["runc"]["options"]["SystemdCgroup"] is True
    except Exception as exc:
        errors.append(f"containerd config.toml invalid: {exc}")

    rendered_count = 0
    for prof in profiles:
        env = make_env(pillar, prof["grains"], existing_files={"/run/systemd/resolve/resolv.conf"})

        for rel in sls_targets:
            tpl_name = rel[len("formulas/") :] if rel.startswith("formulas/") else rel[len("salt/states/") :]
            try:
                rendered = env.get_template(tpl_name).render(tpldir=tpl_name.split("/")[0])
                parsed = yaml.safe_load(rendered)
                rendered_count += 1
                if parsed is not None and not isinstance(parsed, dict):
                    errors.append(f"[{prof['name']}] {rel}: rendered YAML root is not a mapping")
                # Check cmd.run using pipefail sets shell: /bin/bash
                if isinstance(parsed, dict):
                    for sid, sdef in parsed.items():
                        if isinstance(sdef, dict) and "cmd.run" in sdef and isinstance(sdef["cmd.run"], list):
                            args = {}
                            for item in sdef["cmd.run"]:
                                if isinstance(item, dict):
                                    args.update(item)
                            if "pipefail" in str(args.get("name", "")) and args.get("shell") != "/bin/bash":
                                errors.append(f"[{prof['name']}] {rel} ({sid}): uses pipefail without shell: /bin/bash")
                # Check orch/kubernetes.sls requisites reference real state IDs
                if rel == "salt/states/orch/kubernetes.sls" and isinstance(parsed, dict):
                    state_ids = set(parsed.keys())
                    for sid, sdef in parsed.items():
                        if not isinstance(sdef, dict):
                            continue
                        for mod_args in sdef.values():
                            if not isinstance(mod_args, list):
                                continue
                            for item in mod_args:
                                if isinstance(item, dict) and "require" in item:
                                    for req in item["require"]:
                                        if isinstance(req, dict):
                                            for target_id in req.values():
                                                if target_id not in state_ids:
                                                    errors.append(f"[{prof['name']}] {rel} ({sid}): missing requisite {target_id}")
                # Check all salt:// sources resolve to real files or expected runtime binaries
                for match in re.findall(r"salt://[^\s'\",}]+", rendered):
                    clean_url = match.rstrip("/")
                    if clean_url in runtime_binary_sources:
                        continue
                    if resolve_salt_url(clean_url) is None:
                        errors.append(f"[{prof['name']}] {rel}: broken source URL {clean_url}")
            except Exception as exc:
                errors.append(f"[{prof['name']}] {rel}: render/YAML failed: {exc}")

        # Validate Salt master.conf and minion.conf render security & x509_v2 settings cleanly
        for salt_conf in ("salt/files/master.conf.jinja", "salt/files/minion.conf.jinja"):
            try:
                rendered = env.get_template(salt_conf).render()
                parsed = yaml.safe_load(rendered) or {}
                assert parsed.get("features", {}).get("x509_v2") is True, f"features.x509_v2 missing in {salt_conf}"
                if "master.conf" in salt_conf:
                    assert parsed.get("open_mode") is False, "open_mode must be False"
                    assert parsed.get("auto_accept") is False, "auto_accept must be False"
                    assert int(parsed.get("timeout", 0)) >= 300, "master timeout should be >= 300"
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{prof['name']}] {salt_conf}: {exc}")

        # Semantic check on enriched MOTD template
        try:
            motd_out = env.get_template("motd/motd.jinja").render()
            for token in ("SALT-KUBE-LITE", "[Node]", "[Cluster]", "[Quick Ops]", "sklite.health", "API Server"):
                assert token in motd_out, f"Missing '{token}' in rendered MOTD"
        except Exception as exc:
            errors.append(f"[{prof['name']}] motd/motd.jinja semantic check failed: {exc}")

        # Semantic checks on rendered Kubernetes configs
        rendered_yaml_docs: dict[str, list[dict[str, Any]]] = {}
        for rel, ctx in yaml_templates:
            tpl_name = rel[len("formulas/") :]
            try:
                rendered = env.get_template(tpl_name).render(**ctx)
                docs = list(yaml.safe_load_all(rendered))
                assert docs and all(isinstance(d, dict) for d in docs), "empty or non-mapping YAML doc"
                rendered_yaml_docs[rel] = docs
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{prof['name']}] {rel}: YAML template failed: {exc}")

        try:
            enc = rendered_yaml_docs["formulas/kube-apiserver/files/encryption-config.yaml.jinja"][0]
            assert enc["kind"] == "EncryptionConfiguration" and enc["apiVersion"] == "apiserver.config.k8s.io/v1"
            aud = rendered_yaml_docs["formulas/kube-apiserver/files/audit-policy-minimal.yaml.jinja"][0]
            assert aud["apiVersion"] == "audit.k8s.io/v1"
            sched = rendered_yaml_docs["formulas/kube-scheduler/files/kube-scheduler.yaml.jinja"][0]
            assert sched["apiVersion"] == "kubescheduler.config.k8s.io/v1"
            klet = rendered_yaml_docs["formulas/kubelet/files/kubelet-config.yaml.jinja"][0]
            assert klet["cgroupDriver"] == "systemd"
            assert klet["authorization"]["mode"] == "Webhook"
            assert isinstance(klet["tlsCipherSuites"], list)
            assert klet["containerRuntimeEndpoint"] == "unix:///var/run/containerd/containerd.sock"
            rbac_docs = rendered_yaml_docs["formulas/kube-addons/rbac_kubelet.yaml.jinja"]
            assert all(d["apiVersion"] == "rbac.authorization.k8s.io/v1" for d in rbac_docs)
            coredns_docs = rendered_yaml_docs["formulas/kube-addons/coredns/manifests/coredns.yaml"]
            coredns_svc = [d for d in coredns_docs if d["kind"] == "Service"][0]
            assert coredns_svc["spec"]["clusterIP"] == klet["clusterDNS"][0]
        except Exception as exc:
            errors.append(f"[{prof['name']}] Kubernetes manifest semantic assertion failed: {exc}")

        rendered_json: dict[str, dict[str, Any]] = {}
        for rel in json_templates:
            tpl_name = rel[len("formulas/") :]
            try:
                rendered = env.get_template(tpl_name).render()
                parsed = json.loads(rendered)
                assert isinstance(parsed, dict)
                rendered_json[rel] = parsed
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{prof['name']}] {rel}: JSON template failed: {exc}")

        try:
            bridge_subnet = rendered_json["formulas/kube-cni/bridge/files/10-bridge.conf.jinja"]["ipam"]["ranges"][0][0]["subnet"]
            klet_subnet = rendered_yaml_docs["formulas/kubelet/files/kubelet-config.yaml.jinja"][0]["podCIDR"]
            assert bridge_subnet == klet_subnet, f"CNI bridge subnet {bridge_subnet} != kubelet podCIDR {klet_subnet}"
        except Exception as exc:
            errors.append(f"[{prof['name']}] CNI/kubelet podCIDR mismatch: {exc}")

        for rel in systemd_templates:
            tpl_name = rel[len("formulas/") :]
            try:
                rendered = env.get_template(tpl_name).render()
                assert "[Unit]" in rendered and "[Service]" in rendered
                if not (rel.endswith("etcd-defrag.service.jinja") or rel.endswith("etcd-backup.service.jinja")):
                    assert "[Install]" in rendered
                assert "ExecStart=" in rendered
                if rel.endswith("service.kube-apiserver.conf.jinja"):
                    assert "api/all=true" not in rendered, "runtime-config api/all=true must not be enabled"
                    assert "--apiserver-count=" in rendered, "missing --apiserver-count"
                    assert "--service-cluster-ip-range=10.96.0.0/16" in rendered, "expected 10.96.0.0/16 services_cidr"
                    assert "--tls-min-version=VersionTLS12" in rendered, "missing --tls-min-version=VersionTLS12"
                    assert "OOMScoreAdjust=-999" in rendered, "missing OOMScoreAdjust=-999"
                if rel.endswith("service.etcd.conf.jinja"):
                    assert "--quota-backend-bytes=8589934592" in rendered, "missing 8GiB etcd quota"
                    assert "--auto-compaction-retention=1" in rendered, "missing etcd auto-compaction"
                    assert "--enable-v2=false" in rendered, "missing --enable-v2=false"
                    assert "--listen-metrics-urls=http://127.0.0.1:2381" in rendered, "missing etcd metrics URL"
                    assert "OOMScoreAdjust=-999" in rendered, "missing OOMScoreAdjust=-999 on etcd"
                if rel.endswith("service.kube-controller-manager.conf.jinja") or rel.endswith("service.kube-scheduler.conf.jinja"):
                    assert "--bind-address=127.0.0.1" in rendered, f"{rel} must default bind-address to 127.0.0.1"
                    assert "--tls-min-version=VersionTLS12" in rendered, f"{rel} must enforce TLS 1.2+"
                    assert "OOMScoreAdjust=-999" in rendered, f"{rel} must set OOMScoreAdjust=-999"
                if rel.endswith("service.kubelet.conf.jinja") or rel.endswith("service.kube-proxy.conf.jinja"):
                    assert "OOMScoreAdjust=-999" in rendered, f"{rel} must set OOMScoreAdjust=-999"
                    assert "LimitNOFILE=1048576" in rendered, f"{rel} must raise LimitNOFILE"
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{prof['name']}] {rel}: systemd unit failed: {exc}")

        try:
            lb_conf = env.get_template("kube-apiserver-lb/files/kube-apiserver-lb.conf.jinja").render()
            assert "bind 127.0.0.1:16443" in lb_conf, "missing local L4 proxy bind directive"
            assert "option tcp-check" in lb_conf, "missing HAProxy active TCP health check"
            assert "172.16.10.10:6443 check" in lb_conf, "missing master upstream backend"
        except Exception as exc:
            errors.append(f"[{prof['name']}] kube-apiserver-lb check failed: {exc}")

        # Verify P2 kubelet protection, CoreDNS PDB/anti-affinity, Salt SRE config, & monitoring templates
        try:
            klet_doc = rendered_yaml_docs["formulas/kubelet/files/kubelet-config.yaml.jinja"][0]
            assert klet_doc["podPidsLimit"] == 4096
            assert klet_doc["kubeReserved"]["memory"] == "256Mi"
            assert klet_doc["systemReserved"]["memory"] == "256Mi"
            assert klet_doc["evictionHard"]["memory.available"] == "200Mi"
            assert klet_doc["evictionSoft"]["memory.available"] == "300Mi"
            assert klet_doc["tlsMinVersion"] == "VersionTLS12"
            assert klet_doc["shutdownGracePeriod"] == "30s"
            coredns_docs = rendered_yaml_docs["formulas/kube-addons/coredns/manifests/coredns.yaml"]
            assert any(d.get("kind") == "PodDisruptionBudget" for d in coredns_docs if isinstance(d, dict))
            coredns_dep = next(d for d in coredns_docs if isinstance(d, dict) and d.get("kind") == "Deployment")
            assert "podAntiAffinity" in coredns_dep["spec"]["template"]["spec"]["affinity"]
            prom_doc = rendered_yaml_docs["formulas/kube-monitoring/files/prometheus-scrape.yaml.jinja"][0]
            assert len(prom_doc["scrape_configs"]) >= 6
            alert_doc = rendered_yaml_docs["formulas/kube-monitoring/files/k8s-alerts.yaml.jinja"][0]
            assert len(alert_doc["groups"][0]["rules"]) >= 7
            assert pillar["salt"]["master"]["keep_jobs"] == 48
            assert pillar["salt"]["minion"]["master_alive_interval"] == 30
        except Exception as exc:
            errors.append(f"[{prof['name']}] P2 kubelet/monitoring check failed: {exc}")

        # Verify P3 Day-2 add-node & remove-node with explicit node pillar
        try:
            day2_pillar = copy.deepcopy(pillar)
            day2_pillar["node"] = "minion03"
            day2_env = make_env(day2_pillar, prof["grains"], existing_files={"/etc/pki/ca.crt"})
            for orch_rel in ("orch/add-node.sls", "orch/remove-node.sls"):
                doc = yaml.safe_load(day2_env.get_template(orch_rel).render(tpldir="orch"))
                assert isinstance(doc, dict) and doc and "missing-node-pillar" not in doc
                rendered_count += 1
        except Exception as exc:
            errors.append(f"[{prof['name']}] P3 Day-2 orch check failed: {exc}")

        # Verify kube-proxy IPVS mode renders strictARP and scheduler cleanly
        try:
            ipvs_pillar = copy.deepcopy(pillar)
            ipvs_pillar["kubernetes"]["lookup"]["kube-proxy"]["mode"] = "ipvs"
            ipvs_env = make_env(ipvs_pillar, prof["grains"], existing_files={"/etc/pki/ca.crt"})
            ipvs_doc = yaml.safe_load(ipvs_env.get_template("kube-proxy/files/kube-proxy-config.yaml.jinja").render())
            assert ipvs_doc["mode"] == "ipvs" and ipvs_doc["ipvs"]["strictARP"] is True
            rendered_count += 1
        except Exception as exc:
            errors.append(f"[{prof['name']}] kube-proxy ipvs render check failed: {exc}")

        try:
            enc_doc = rendered_yaml_docs["formulas/kube-apiserver/files/encryption-config.yaml.jinja"][0]
            providers = enc_doc["resources"][0]["providers"]
            assert "aesgcm" in providers[0], f"Expected primary encryption provider aesgcm, got {providers[0]}"
            assert providers[0]["aesgcm"]["keys"][0]["secret"], "Encryption key secret must be non-empty"
        except Exception as exc:
            errors.append(f"[{prof['name']}] encryption-config check failed: {exc}")

        for rel in other_templates:
            tpl_name = rel[len("formulas/") :]
            try:
                rendered = env.get_template(tpl_name).render()
                assert rendered.strip(), "rendered empty"
                rendered_count += 1
            except Exception as exc:
                errors.append(f"[{prof['name']}] {rel}: template failed: {exc}")

    # Verify empty-mine and empty-entry cold bootstrap safety on ca-cert & get-serviceaccount-key
    cold_env = make_env(pillar, profiles[0]["grains"], existing_files=set())
    cold_env.globals["salt"]._mine.clear()
    cold_env.globals["salt"]._mine[("roles:ca", "ca.crt")] = {"salt": {}}
    cold_env.globals["salt"]._mine[("roles:ca", "ca.key")] = {"salt": {}}
    cold_env.globals["salt"]._mine[("roles:ca", "sa.crt")] = {"salt": {}}
    cold_env.globals["salt"]._mine[("roles:ca", "sa.key")] = {"salt": {}}
    cold_env.globals["salt"]._mine[("roles:ca", "encryption.key")] = {"salt": ""}
    for rel in (
        "caserver/ca-cert.sls",
        "kube-apiserver/get-serviceaccount-key.sls",
        "caserver/initca.sls",
        "caserver/generate-encryption-key.sls",
        "kube-apiserver/files/encryption-config.yaml.jinja",
    ):
        try:
            rendered = cold_env.get_template(rel).render(tpldir=rel.split("/")[0])
            yaml.safe_load(rendered)
            rendered_count += 1
        except Exception as exc:
            errors.append(f"[cold-bootstrap] {rel}: {exc}")

    if errors:
        print(f"RENDER VALIDATION FAILED ({len(errors)} errors across {rendered_count} renders):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(f"RENDER VALIDATION PASSED: {rendered_count} templates rendered & semantically verified across {len(profiles)} OS/arch profiles + cold bootstrap!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
