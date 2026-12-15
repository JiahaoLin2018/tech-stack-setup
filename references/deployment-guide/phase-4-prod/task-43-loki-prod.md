# Task 43 — Loki 生产部署

> 部署生产日志聚合后端（物理孤岛）。对应 architecture-blueprint.md 第五部分阶段四 4-9。

## 前置条件

| 条件 | 说明 |
|------|------|
| 前置 task | task-01（DNS），hosts.lan 含 `loki-prod.renew.com` |
| 端口 | :3100 / :9096 |

## 架构约束

- B 类，生产物理孤岛独立 1 套
- 生产单租户独占 VPC，保持 `LOKI_AUTH_ENABLED=false`（通过 VPC 安全组 + 生产 WireGuard 隔离访问，避免无 `X-Scope-OrgID` 报 401）
- ruler 推送告警到 `alertmanager-prod.renew.com:9093`（task-44 提供）

## 关键配置

| 变量 | prod 值 |
|------|--------|
| `ENV` | `prod` |
| `LOKI_AUTH_ENABLED` | `false`（单租户 VPC 隔离） |
| `ALERTMANAGER_HOST` | `alertmanager-prod.renew.com` |
| `LOKI_MEMORY_LIMIT` | `1g` |

## 部署命令

```bash
/setup-loki start --host <LOKI_PROD_IP> --env prod --user <USER> --password <PASS>
/setup-loki verify --host <LOKI_PROD_IP> --env prod --user <USER> --password <PASS>
```

## 验证标准

- [ ] `curl http://loki-prod.renew.com:3100/ready` 返回 ready
- [ ] OTLP 推送：`POST http://loki-prod.renew.com:3100/otlp/v1/logs` 返回 200/204
- [ ] 查询接口：`GET http://loki-prod.renew.com:3100/loki/api/v1/labels` 返回 200
- [ ] `LOKI_AUTH_ENABLED=false` 与 OTel Collector / Grafana 数据源保持一致

## 资源建议

| 内存 | CPU | 磁盘 |
|------|-----|------|
| 1 GB | 1-2 核 | 1 TB+ |

## 并行说明

与 task-42（Tempo prod）/ task-41（K3s prod）可并行。

## 注意事项

- 生产 Loki `:3100` 端口仅在生产 VPC 安全组内对 OTel Collector prod / Grafana prod 放行，禁止暴露公网
- 如未来演进为多租户 SaaS 共享 Loki，再统一开启 `LOKI_AUTH_ENABLED=true` 并同步在 OTel Collector 与 Grafana 数据源配置 `X-Scope-OrgID` 请求头

## 后续步骤

- task-46（OTel Collector prod）以本服务为 Logs 后端
- task-45（Grafana prod）数据源需配置租户头
