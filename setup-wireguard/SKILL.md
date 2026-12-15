---
name: setup-wireguard
description: 使用 Docker Compose 部署双域独立 WireGuard VPN（wg-easy v14），支持 --env nonprod（测试机房 10.21.0.0/24 + dnsmasq）与 --env prod（阿里云生产 VPC 10.31.0.0/24 + PrivateZone），提供隐身 UDP 加密隧道、仅本机监听的管理台及跨界发布节点最小权限白名单模板。当用户需要部署、启停、查看状态或验证 WireGuard VPN 时触发此 skill。
argument-hint: "[start|stop|status|verify|logs] [--env nonprod|prod] [--host <ip>] [--user <user>] [--password <pass>|--key <path>]"
disable-model-invocation: true
---

> **路径约定**：本文档中 `<skill_dir>` 指 SKILL.md 所在目录（安装后为 `~/.claude/skills/setup-wireguard`）。

# setup-wireguard — 双域独立 WireGuard VPN

使用 `ghcr.io/wg-easy/wg-easy:14` 部署 WireGuard 隐身加密隧道，按 B 类契约支持测试机房（`nonprod`）与阿里云生产 VPC（`prod`）双实例物理隔离。

## 参数契约（B 类：域级共用）

| 参数 | 取值 | 默认值 | 说明 |
|---|---|---|---|
| `--env` | `nonprod` \| `prod` | `nonprod` | 传入其他值立即报错退出 |

| 域 | 容器名 | 远程部署目录 | 客户端网段 | 默认推送 DNS |
|---|---|---|---|---|
| `nonprod` | `tech-wireguard-nonprod` | `/opt/tech-stack/wireguard-nonprod/` | `10.21.0.0/24` | 测试机房 `dnsmasq` IP |
| `prod` | `tech-wireguard-prod` | `/opt/tech-stack/wireguard-prod/` | `10.31.0.0/24` | 阿里云 PrivateZone `100.100.2.136` |

## Actions

| Action | 说明 |
|---|---|
| `start` | 部署并启动 WireGuard 容器，配置分流路由、DNS 与最小权限策略（默认） |
| `stop` | 停止并移除 WireGuard 容器（保留 `/etc/wireguard` 密钥与客户端数据） |
| `status` | 查看容器状态与 `wg show` 隧道握手信息 |
| `verify` | 验证 UDP 监听、Web UI 仅本机绑定、IP 转发与分流规则 |
| `logs` | 查看容器日志（最近 50 行） |

## 关键安全约束

1. **Web 管理台严禁暴露公网**：固定映射 `127.0.0.1:${WG_UI_PORT}:51821/tcp`，仅通过 SSH 端口转发访问。
2. **锁定镜像大版本**：固定使用 `ghcr.io/wg-easy/wg-easy:14`，禁止使用无 tag 的 `latest`。
3. **生产封口防锁死铁律**：部署并验证通过 WireGuard + SSH 密钥登录 **ECS 的 VPC 内网 IP** 后，再在阿里云安全组删除公网 `TCP 22`；极端故障走阿里云控制台 VNC/Workbench 兜底。
4. **跨界节点最小权限**：测试机房 `gitlab-runner (prod)`（`10.31.0.5`）与 `Apollo Portal`（`10.31.0.6`）客户端配置**不写 `DNS =` 项**，生产侧防火墙仅放行必要端口（`:6443/:8605` 与 `:8605/:8615`）。
5. **敏感数据保护**：`/opt/tech-stack/wireguard-{env}/data/` 含私钥与配置，加密离线备份，禁止提交 Git。

> 踩坑记录详见 [pitfalls.md](references/pitfalls.md)。
