# Task 45 — Grafana 生产部署

> 部署生产统一可视化看板。对应 architecture-blueprint.md 第五部分阶段四 4-9。

## 前置条件

| 条件 | 说明 |
|------|------|
| 前置 task | task-42/43/44（Tempo/Loki/Prometheus prod 数据源）+ 阿里云 PrivateZone + 生产 WireGuard |
| 端口 | :3000 |

## 架构约束

- B 类，生产物理孤岛独立 1 套
- 生产域不部署 `infra-nginx`（方案 B），运维连接生产 WireGuard VPN 后通过阿里云 PrivateZone 域名 + 端口直连 `http://grafana-prod.renew.com:3000`
- 生产建议 LDAP / OAuth 认证

## 关键配置

| 变量 | prod 值 |
|------|--------|
| `ENV` | `prod` |
| `GRAFANA_ADMIN_PASSWORD` | `<PASS>` |
| `GRAFANA_ROOT_URL` | `http://grafana-prod.renew.com:3000` |
| `PROMETHEUS_HOST` | `prometheus-prod.renew.com` |
| `TEMPO_HOST` | `tempo-prod.renew.com` |
| `LOKI_HOST` | `loki-prod.renew.com` |
| 容器内存 | 512m |

## 部署命令

```bash
/setup-grafana start --host <GRAFANA_PROD_IP> --env prod --user <USER> --password <PASS>
/setup-grafana verify --host <GRAFANA_PROD_IP> --env prod --user <USER> --password <PASS>
```

## 验证标准

- [ ] 连接生产 WireGuard 后 `http://grafana-prod.renew.com:3000` 可登录
- [ ] 三个数据源就绪（Prometheus / Tempo / Loki）自动 Provisioning 且 Test 全绿
- [ ] 生产 Dashboard 数据正常

## 资源建议

| 内存 | CPU | 磁盘 |
|------|-----|------|
| 512 MB | 0.5-1 核 | 20 GB |

## 并行说明

必须在 task-44（Prometheus prod）就绪后部署。

## 注意事项

- `GRAFANA_ROOT_URL` 必须设为反代域名
- 修改默认 admin 密码（密码记录到 `env/grafana-prod.md`）
- 生产强烈建议接入 LDAP / OAuth
- Loki 数据源由 provisioning 模板生成（`editable: false`），如需添加 `X-Scope-OrgID: prod` 租户头，部署后手动 SSH 到主机编辑 `/opt/tech-stack/grafana-prod/conf/grafana/provisioning/datasources/datasources.yml`，在 Loki 数据源 `jsonData` 增补 `httpHeaderName1: 'X-Scope-OrgID'` 和 `secureJsonData.httpHeaderValue1: 'prod'`，并 `docker compose restart` 容器

## 后续步骤

- 导入生产 Dashboard
- 验证跨网段 UI 访问（开发者从内网通过 infra-nginx 反代访问）
