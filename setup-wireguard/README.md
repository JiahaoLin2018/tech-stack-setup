# setup-wireguard — 双域独立 WireGuard VPN

使用 `ghcr.io/wg-easy/wg-easy:14` 为 **自建测试机房（`nonprod`）** 与 **阿里云生产 VPC（`prod`）** 部署两套完全物理隔离的 WireGuard 隐身加密隧道，全面替代 OpenVPN。

## 架构定位

| 实例 | 部署位置 | 地址池 | 推送 DNS | 面向人员 / 节点 |
|---|---|---|---|---|
| `tech-wireguard-nonprod` | 自建测试机房边缘节点 | `10.21.0.0/24` | 机房 `dnsmasq` IP | 研发、测试、运维（仅通机房 `10.20.0.0/16`，**碰不到生产**） |
| `tech-wireguard-prod` | 阿里云生产 VPC 边缘 ECS | `10.31.0.0/24` | 阿里云 PrivateZone `100.100.2.136` | 运维/发布管理员 + 机房唯二跨界机（`runner-prod`、`Apollo Portal`） |

## 安装

```bash
bash setup-wireguard/install.sh
```

## 快速开始

```bash
# 1. 复制并编辑配置模板（按 nonprod / prod 分别配置）
cp setup-wireguard/references/.env.example setup-wireguard/references/.env

# 2. 部署测试机房 WireGuard
/setup-wireguard start --env nonprod --host <IDC_WG_IP> --user root --key ~/.ssh/id_ed25519

# 3. 部署阿里云生产 WireGuard
/setup-wireguard start --env prod --host <PROD_WG_ECS_IP> --user root --key ~/.ssh/id_ed25519
```

## 生产阿里云安全组入方向基线（仅保留 3 条）

| 协议与端口 | 授权对象 | 说明 |
|---|---|---|
| `TCP 80` | `0.0.0.0/0` | `edge-nginx (prod)` HTTP → HTTPS 301 |
| `TCP 443` | `0.0.0.0/0` | `edge-nginx (prod)` HTTPS 统一入口（按域名公开/白名单） |
| `UDP 51820`（推荐改高位端口如 `58219`） | `0.0.0.0/0`（或收紧至 `<测试机房公网IP>/32`） | WireGuard 隐身加密隧道（无私钥探测包绝对静默丢弃） |

> 彻底封死公网 `22 (SSH)`、`3306`/`6379`/`27017`/`5672`、`6443 (K3s)`、`51821 (wg-easy UI)`。

## 管理后台访问（通过 SSH 隧道）

`wg-easy` 管理台仅绑定宿主机 `127.0.0.1:51821`，不对外暴露：

```bash
# 初始期（22 未封口前）或连上 WireGuard 后（连 ECS 的 VPC 内网 IP）
ssh -N -L 51821:127.0.0.1:51821 root@<ECS_VPC_INTERNAL_IP>
# 本地浏览器打开 http://127.0.0.1:51821 新增/禁用客户端（禁用立即生效且不断开其他人）
```

## 运维连入生产 WireGuard 后如何访问生产服务（方案 B）

连上生产 WireGuard 后，PrivateZone 自动生效，直接通过 `域名:端口` 访问：

| 服务 | 访问地址 |
|---|---|
| 生产 Grafana | `http://grafana-prod.renew.com:3000` |
| 生产 RabbitMQ 管理台 | `http://rabbitmq-prod.renew.com:15672` |
| 生产 Consul UI | `http://consul-prod.renew.com:8500` |
| 生产 Prometheus / Alertmanager | `http://prometheus-prod.renew.com:9090` / `:9093` |
| 生产 MongoDB / MySQL / Redis | `mongodb-prod.renew.com:27017` / `mysql-prod.renew.com:3306` / `redis-prod.renew.com:6379` |
| 生产 K3s | 本地 `kubectl` 直连 `k3s-prod.renew.com:6443` |
| 生产 ECS SSH | `ssh -i ~/.ssh/id_ed25519 root@<ECS_VPC内网IP>`（**不连 `10.31.0.1`**） |

## 目录结构

```
setup-wireguard/
├── SKILL.md
├── README.md
├── install.sh
├── actions/
│   ├── start.md
│   ├── stop.md
│   ├── status.md
│   ├── verify.md
│   └── logs.md
└── references/
    ├── docker-compose.yml
    ├── .env.example
    ├── cross-domain-wg.conf.tpl   # runner-prod / Apollo Portal 跨界客户端模板
    └── pitfalls.md
```
