# Production pillar (`env=prod`)

Generate this directory automatically from your bare-metal inventory instead of editing files by hand:

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
```

`make all env=prod` layers `pillar/local/` defaults beneath `pillar/prod/` overrides and copies `salt/local/` into `dist/salt/prod/`, so you do not need to duplicate shared pillar files.

Run a dry-run preview before applying production changes:

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
```

Do not commit live encryption keys, cloud credentials, or `inventory/cluster.yaml` to Git. Inject external encryption keys from Vault, Salt SDB, or GPG-encrypted pillar, or leave `encryption_key` empty to generate a unique 32-byte key on the CA node.
