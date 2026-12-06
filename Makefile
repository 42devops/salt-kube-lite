SHELL := /bin/bash
GIT_SHA := $(shell git rev-parse --short=8 HEAD 2>/dev/null || echo dev)
SHASUM := $(shell [ "$$(uname)" = "Darwin" ] && echo "shasum -a 256" || echo "sha256sum")
env ?= local
ARCH ?= $(shell case "$$(uname -m)" in arm64|aarch64) echo arm64;; *) echo amd64;; esac)
INVENTORY ?= inventory/cluster.yaml
NODE ?=

ver_of = $(shell awk '/^$(1):/{f=1} f&&/version:/{gsub(/["'\'']/,"",$$2);print $$2;exit}' versions.yaml)
ETCD_VERSION := $(call ver_of,etcd)
CNI_PLUGINS_VERSION := $(call ver_of,cni_plugins)
CONTAINERD_VERSION := $(call ver_of,containerd)
CRICTL_VERSION := $(call ver_of,crictl)

.PHONY: all lint test package clean download preflight render-inventory deploy offline-bundle bump-versions

all:
	@mkdir -p dist/salt/$(env) dist/pillar/$(env)
	@rsync -a ./salt/states/ ./dist/salt/$(env)/ --delete
	@[ "$(env)" = "local" ] || (sed -i.bak "1s/^local:/$(env):/" ./dist/salt/$(env)/top.sls && rm -f ./dist/salt/$(env)/top.sls.bak)
	@rsync -a ./salt/_macros/ ./dist/salt/$(env)/_macros/ --delete
	@rsync -a ./salt/_modules/ ./dist/salt/$(env)/_modules/ --delete
	@rsync -a ./salt/reactor/ ./dist/reactor/ --delete
	@rsync -a ./salt/formulas/ ./dist/formulas/ --delete
	@rsync -a ./salt/pillar/local/ ./dist/pillar/$(env)/ --delete
	@if [ "$(env)" != "local" ] && [ -d "./salt/pillar/$(env)" ]; then rsync -a ./salt/pillar/$(env)/ ./dist/pillar/$(env)/; fi
	@if [ "$(env)" != "local" ] && [ ! -f "./salt/pillar/$(env)/top.sls" ]; then \
	  sed -i.bak "1s/^local:/$(env):/" ./dist/pillar/$(env)/top.sls && rm -f ./dist/pillar/$(env)/top.sls.bak; \
	fi
	@if [ "$(env)" != "local" ] && [ ! -f "./salt/pillar/$(env)/salt/minion.sls" ]; then \
	  sed -i.bak "s/saltenv: local/saltenv: $(env)/" ./dist/pillar/$(env)/salt/minion.sls && rm -f ./dist/pillar/$(env)/salt/minion.sls.bak; \
	fi
	@mkdir -p dist/formulas/{kube-apiserver,kube-controller-manager,kube-scheduler,kubectl,kube-proxy,kubelet,etcd,containerd}/files dist/formulas/kube-cni/cni/files
	@if [ -f scripts/binaries/kube-apiserver ]; then \
	  for b in kube-apiserver kube-controller-manager kube-scheduler kubectl kube-proxy kubelet; do \
	    rsync -a "scripts/binaries/$$b" "dist/formulas/$$b/files/"; \
	  done; \
	  rsync -a "scripts/binaries/etcd-$(ETCD_VERSION)-linux-$(ARCH).tar.gz" dist/formulas/etcd/files/; \
	  rsync -a "scripts/binaries/cni-plugins-linux-$(ARCH)-$(CNI_PLUGINS_VERSION).tgz" dist/formulas/kube-cni/cni/files/; \
	  rsync -a "scripts/binaries/containerd-$(CONTAINERD_VERSION)-linux-$(ARCH).tar.gz" "scripts/binaries/crictl-$(CRICTL_VERSION)-linux-$(ARCH).tar.gz" "scripts/binaries/runc.$(ARCH)" dist/formulas/containerd/files/; \
	else \
	  echo "Warning: scripts/binaries not found. Run 'make download' first (or set local_install: False in pillar)."; \
	fi
	@echo "$(GIT_SHA)" > ./dist/SHA
	@if [ "$(MANIFEST)" = "1" ]; then \
	  find ./dist -type f | sort | xargs $(SHASUM) | sed "s;./dist;/srv;" > dist/MANIFEST && \
	  $(SHASUM) dist/MANIFEST | cut -d' ' -f1 > dist/MANIFEST.sha256; \
	fi
	@echo "Salt $(env) env is ready in ./dist (ARCH=$(ARCH))."

lint test:
	@tests/lint.sh

package:
	@$(MAKE) all MANIFEST=1 env=$(env) ARCH=$(ARCH)
	@tar czf "dist/salt_config-$(GIT_SHA).tgz" --exclude='salt_config-*.tgz' ./dist/
	@echo "Package ./dist/salt_config-$(GIT_SHA).tgz is ready."

clean:
	@./lab/lab.sh down >/dev/null 2>&1 || true
	@rm -rf dist

download:
	@ARCH=$(ARCH) ./scripts/download.sh

preflight:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) preflight

render-inventory:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) render

deploy:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) deploy

deploy-%:
	@./scripts/deploy-baremetal.sh -i $(INVENTORY) $* $(if $(NODE),--node $(NODE))

offline-bundle:
	@./scripts/offline-bundle.sh pack --arch $(ARCH) --env $(env)

bump-versions:
	@uv run --with pyyaml scripts/bump-versions.py --check

lab-ha-failover:
	@LAB_TOPO=ha ./lab/lab.sh ha-failover

lab-%:
	@./lab/lab.sh $* $(if $(filter ssh,$*),$(NODE))
