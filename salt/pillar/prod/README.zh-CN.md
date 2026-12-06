# 生产环境 Pillar（`env=prod`）

[English](./README.md) | 简体中文

请通过裸金属清单文件自动生成本目录，不要手工编辑生成后的文件：

```bash
cp inventory/cluster.example.yaml inventory/cluster.yaml
make render-inventory INVENTORY=inventory/cluster.yaml
```

执行 `make all env=prod` 时，构建脚本会以 `salt/pillar/local/` 作为默认基线，将 `salt/pillar/prod/` 覆盖层叠加其上，并把 `salt/states/` 复制到 `dist/salt/prod/`，因此无需在生产目录重复维护公共 Pillar。

在生产环境应用变更前先执行 Dry-Run 预览差异：

```bash
make deploy-plan INVENTORY=inventory/cluster.yaml
```

不要将线上加密密钥、云凭据或 `inventory/cluster.yaml` 提交到 Git。外部密钥请通过 Vault、Salt SDB 或 GPG 加密 Pillar 注入；若将 `encryption_key` 留空，CA 节点会在首次部署时自动生成唯一的 32 字节密钥。
