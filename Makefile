SHELL := /bin/bash
GIT_SHA := $(shell git log --pretty=oneline 2>/dev/null | head -n1 | cut -c1-8)
PACKAGE := salt_config-$(GIT_SHA).tgz
SHASUM := $(shell test `uname` = 'Darwin' && echo "shasum -a 256" || echo "sha256sum")
env ?= local
UNAME_M := $(shell uname -m)
ifeq ($(UNAME_M),arm64)
  DEFAULT_ARCH := arm64
else ifeq ($(UNAME_M),aarch64)
  DEFAULT_ARCH := arm64
else
  DEFAULT_ARCH := amd64
endif
ARCH ?= $(DEFAULT_ARCH)

# GA component versions (Kubernetes v1.32.x)
KUBE_VERSION ?= v1.32.3
ETCD_VERSION ?= v3.5.36
CNI_PLUGINS_VERSION ?= v1.6.2
CONTAINERD_VERSION ?= 2.2.10
RUNC_VERSION ?= v1.4.4
CRICTL_VERSION ?= v1.32.0

.PHONY: all localinstall lint test package clean download preflight render-inventory deploy deploy-plan deploy-verify deploy-upgrade deploy-rotate-certs deploy-rotate-encryption-key deploy-backup deploy-health deploy-certs deploy-drift deploy-add-node deploy-remove-node offline-bundle bump-versions lab-up lab-deploy lab-day2 lab-scale lab-e2e lab-ssh lab-status lab-plan lab-health lab-certs lab-drift lab-backup lab-rotate-certs lab-rotate-encryption-key lab-verify lab-down e2e e2e-up e2e-orch e2e-smoke e2e-down

all:
	@mkdir -p dist/salt/$(env) dist/pillar/$(env)
	@if [ -d "./salt/$(env)" ]; then \
	  rsync -a ./salt/$(env)/ ./dist/salt/$(env)/ --delete; \
	else \
	  rsync -a ./salt/local/ ./dist/salt/$(env)/ --delete; \
	  sed -i.bak "1s/^local:/$(env):/" ./dist/salt/$(env)/top.sls && rm -f ./dist/salt/$(env)/top.sls.bak; \
	fi
	@rsync -a ./_grains/ ./dist/salt/$(env)/_grains/ --delete
	@rsync -a ./_macros/ ./dist/salt/$(env)/_macros/ --delete
	@rsync -a ./_states/ ./dist/salt/$(env)/_states/ --delete
	@rsync -a ./_modules/ ./dist/salt/$(env)/_modules/ --delete
	@rsync -a ./reactor/ ./dist/reactor/ --delete
	@rsync -a ./formulas/ ./dist/formulas/ --delete
	@rsync -a ./pillar/local/ ./dist/pillar/$(env)/ --delete
	@if [ "$(env)" != "local" ] && [ -d "./pillar/$(env)" ]; then \
	  rsync -a ./pillar/$(env)/ ./dist/pillar/$(env)/; \
	fi
	@if [ "$(env)" != "local" ] && [ ! -f "./pillar/$(env)/salt/minion.sls" ]; then \
	  sed -i.bak "s/saltenv: local/saltenv: $(env)/" ./dist/pillar/$(env)/salt/minion.sls && rm -f ./dist/pillar/$(env)/salt/minion.sls.bak; \
	fi
	@echo "Copying local binaries (ARCH=$(ARCH)) to ./dist..."
	@mkdir -p dist/formulas/kube-apiserver/files \
	          dist/formulas/kube-controller-manager/files \
	          dist/formulas/kube-scheduler/files \
	          dist/formulas/kubectl/files \
	          dist/formulas/kube-proxy/files \
	          dist/formulas/kubelet/files \
	          dist/formulas/etcd/files \
	          dist/formulas/kube-cni/cni/files \
	          dist/formulas/containerd/files
	@if [ -f scripts/binaries/kube-apiserver ]; then \
	  rsync -a scripts/binaries/kube-apiserver dist/formulas/kube-apiserver/files/; \
	  rsync -a scripts/binaries/kube-controller-manager dist/formulas/kube-controller-manager/files/; \
	  rsync -a scripts/binaries/kube-scheduler dist/formulas/kube-scheduler/files/; \
	  rsync -a scripts/binaries/kubectl dist/formulas/kubectl/files/; \
	  rsync -a scripts/binaries/kube-proxy dist/formulas/kube-proxy/files/; \
	  rsync -a scripts/binaries/kubelet dist/formulas/kubelet/files/; \
	  rsync -a scripts/binaries/etcd-$(ETCD_VERSION)-linux-$(ARCH).tar.gz dist/formulas/etcd/files/; \
	  rsync -a scripts/binaries/cni-plugins-linux-$(ARCH)-$(CNI_PLUGINS_VERSION).tgz dist/formulas/kube-cni/cni/files/; \
	  rsync -a scripts/binaries/containerd-$(CONTAINERD_VERSION)-linux-$(ARCH).tar.gz dist/formulas/containerd/files/; \
	  rsync -a scripts/binaries/crictl-$(CRICTL_VERSION)-linux-$(ARCH).tar.gz dist/formulas/containerd/files/; \
	  rsync -a scripts/binaries/runc.$(ARCH) dist/formulas/containerd/files/; \
	else \
	  echo "Warning: scripts/binaries not found. Run 'make download' first (or set local_install: False in pillar)."; \
	fi
	@echo "$(GIT_SHA)" > ./dist/SHA
	@if [ "$(MANIFEST)" = "1" ]; then \
	  find ./dist -type f | sort | xargs $(SHASUM) | sed "s;./dist;/srv;" > MANIFEST; \
	  $(SHASUM) MANIFEST | cut -d\  -f1 > MANIFEST.sha256; \
	  mv MANIFEST* ./dist/; \
	fi
	@echo "Salt $(env) env is ready in ./dist (ARCH=$(ARCH)). Enjoy!"

localinstall:
	@rsync -a scripts/binaries/kube-apiserver dist/formulas/kube-apiserver/files/
	@rsync -a scripts/binaries/kube-controller-manager dist/formulas/kube-controller-manager/files/
	@rsync -a scripts/binaries/kube-scheduler dist/formulas/kube-scheduler/files/
	@rsync -a scripts/binaries/kubectl dist/formulas/kubectl/files/
	@rsync -a scripts/binaries/kube-proxy dist/formulas/kube-proxy/files/
	@rsync -a scripts/binaries/kubelet dist/formulas/kubelet/files/
	@rsync -a scripts/binaries/etcd-$(ETCD_VERSION)-linux-$(ARCH).tar.gz dist/formulas/etcd/files/
	@rsync -a scripts/binaries/cni-plugins-linux-$(ARCH)-$(CNI_PLUGINS_VERSION).tgz dist/formulas/kube-cni/cni/files/
	@rsync -a scripts/binaries/containerd-$(CONTAINERD_VERSION)-linux-$(ARCH).tar.gz dist/formulas/containerd/files/
	@rsync -a scripts/binaries/crictl-$(CRICTL_VERSION)-linux-$(ARCH).tar.gz dist/formulas/containerd/files/
	@rsync -a scripts/binaries/runc.$(ARCH) dist/formulas/containerd/files/

lint:
	@tests/lint.sh

test: lint
	@true

package:
	@$(MAKE) all MANIFEST=1 env=$(env) ARCH=$(ARCH)
	@tar czf $(PACKAGE) ./dist/
	@mv -f $(PACKAGE) ./dist/
	@echo "Package ./dist/$(PACKAGE) is ready."

clean:
	@echo "Cleaning local lab (if running)..."
	@./scripts/lab.sh down >/dev/null 2>&1 || true
	@echo -n "Removing ./dist directory..."
	@rm -rf dist
	@echo "DONE"

download:
	@echo "Downloading binaries (ARCH=$(ARCH)) to ./scripts/binaries ..."
	@ARCH=$(ARCH) KUBE_VERSION=$(KUBE_VERSION) ETCD_VERSION=$(ETCD_VERSION) \
	  CNI_PLUGINS_VERSION=$(CNI_PLUGINS_VERSION) CONTAINERD_VERSION=$(CONTAINERD_VERSION) \
	  RUNC_VERSION=$(RUNC_VERSION) CRITOOLS_VERSION=$(CRICTL_VERSION) \
	  ./scripts/download.sh

# Bare-metal zero-to-production automation targets (require INVENTORY=inventory/cluster.yaml)
INVENTORY ?= inventory/cluster.yaml
NODE ?=

preflight:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) preflight

render-inventory:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) render

deploy:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) deploy

deploy-plan:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) plan

deploy-verify:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) verify

deploy-upgrade:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) upgrade

deploy-rotate-certs:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) rotate-certs

deploy-rotate-encryption-key:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) rotate-encryption-key

deploy-backup:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) backup

deploy-health:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) health

deploy-certs:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) certs

deploy-drift:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) drift

deploy-add-node:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) add-node --node $(NODE)

deploy-remove-node:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) remove-node --node $(NODE)

offline-bundle:
	@./scripts/offline-bundle.sh pack --arch $(ARCH) --env $(env)

bump-versions:
	@uv run --with pyyaml scripts/bump-versions.py --check

# Universal local systemd + SSH lab (auto-detects Docker or Podman; LAB_OS=ubuntu24|rocky9; LAB_TOPO=converged|ha)
lab-up:
	@./scripts/lab.sh up

lab-deploy:
	@./scripts/lab.sh deploy

lab-day2:
	@./scripts/lab.sh day2

lab-scale:
	@./scripts/lab.sh scale

lab-ha-failover:
	@LAB_TOPO=ha ./scripts/lab.sh ha-failover

lab-e2e:
	@./scripts/lab.sh e2e

lab-ssh:
	@./scripts/lab.sh ssh $(NODE)

lab-status:
	@./scripts/lab.sh status

lab-plan:
	@./scripts/lab.sh plan

lab-health:
	@./scripts/lab.sh health

lab-certs:
	@./scripts/lab.sh certs

lab-drift:
	@./scripts/lab.sh drift

lab-backup:
	@./scripts/lab.sh backup

lab-rotate-certs:
	@./scripts/lab.sh rotate-certs

lab-rotate-encryption-key:
	@./scripts/lab.sh rotate-encryption-key

lab-verify:
	@./scripts/lab.sh verify

lab-down:
	@./scripts/lab.sh down

# Fast Podman P0/P1/P2/P3 deep-assertion suite (used by verify-salt-kube-lite skill)
e2e: all
	@./tests/e2e/run.sh all

e2e-up: all
	@./tests/e2e/run.sh up

e2e-orch: all
	@./tests/e2e/run.sh orch

e2e-smoke:
	@./tests/e2e/run.sh smoke

e2e-down:
	@./tests/e2e/run.sh down
