# Task 39 — RabbitMQ PROD 部署

> 部署 PROD 环境 RabbitMQ（K3s 外部独立 Docker Compose）。对应 architecture-blueprint.md 第五部分阶段四。

## 前置条件

| 条件 | 说明 |
|------|------|
| 前置 task | 生产独立 DNS（PrivateZone / 独立生产 DNS）+ 生产 WireGuard |
| 端口 | :5672（AMQP）/ :15672（管理 UI）/ :15692（Prometheus 内置插件） |
| 管理 UI 入口 | 方案 B 不经 `infra-nginx`，运维连生产 WireGuard 后直连 `http://rabbitmq-prod.renew.com:15672` |

## 架构约束

- A 类环境级完全独立
- 默认 `guest` 账户已禁用，必须配置自定义管理员
- 内置 `rabbitmq_prometheus` 插件（无需独立 exporter）
- 推荐 Quorum Queue（持久化）

## 关键配置

| 变量 | prod 值 |
|------|--------|
| `ENV` | `prod` |
| `RABBITMQ_USER` | `admin` 或自定义 |
| `RABBITMQ_PASSWORD` | `<PASS>` |
| 容器内存 | 2g |

## 部署命令

```bash
/setup-rabbitmq start --host <RABBITMQ_PROD_IP> --env prod --user <USER> --password <PASS>
/setup-rabbitmq verify --host <RABBITMQ_PROD_IP> --env prod --user <USER> --password <PASS>
```

## 验证标准

- [ ] 连接生产 WireGuard 后 `http://rabbitmq-prod.renew.com:15672` 管理 UI 可登录
- [ ] AMQP 直连：`rabbitmq-prod.renew.com:5672` 端口可达
- [ ] `curl http://rabbitmq-prod.renew.com:15692/metrics` 返回 rabbitmq_prometheus 指标

## 资源建议

| 内存 | CPU | 磁盘 |
|------|-----|------|
| 2g | 1-2 核 | 50 GB |

## 并行说明

与同环境其他中间件完全并行。

## 注意事项

- 生产域不部署 `infra-nginx`，`rabbitmq-prod.renew.com` 统一登记在生产独立 DNS（PrivateZone / 独立生产 DNS），安全组仅放行生产 VPC 内网与生产 WireGuard 网段（`10.31.0.0/24`）

## 后续步骤

- 密码记录到 `env/rabbitmq-prod.md`
- task-44 通过 `rabbitmq-prod.renew.com:15692` 抓取 metrics
