# Production pillar (`env=prod`)

English | [简体中文](./README.zh-CN.md)

Generate this directory from your bare-metal inventory instead of editing files by hand:

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
```

`make all env=prod` layers `salt/pillar/local/` defaults beneath `salt/pillar/prod/` overrides and copies `salt/states/` into `dist/salt/prod/`, avoiding duplicate shared pillar files.

Preview changes before applying them in production:

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
```

Keep live encryption keys, cloud credentials, and `inventory/cluster.yaml` out of Git. Inject external encryption keys from Vault, Salt SDB, or GPG-encrypted pillar, or leave `encryption_key` empty so the CA node generates a unique 32-byte key on first boot.
