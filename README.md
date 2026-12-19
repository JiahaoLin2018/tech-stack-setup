# Tech Stack Setup

> **FinTech 级多环境隔离微服务基础设施部署方案** — 基于 Docker Compose + K3s 混合架构，覆盖 Spring Boot 3.5 + Spring Cloud 2025.0 + JDK 21 体系。
>
> 每个服务对应一个 `setup-*` skill，通过 SSH（Python paramiko）远程部署到目标服务器。

---

## 架构总览

```
┌─────────────────────────────────────────────────────────────────────────┐
│   FinTech 双域物理孤岛架构（无论自建机房还是上云，均严格遵循同一套布局）   │
├───────────────────────────────────┬─────────────────────────────────────┤
│  非生产域（测试机房 / 非生产 VPC） │  生产域（物理孤岛：阿里云/独立机房） │
│  ① 测试域独有（生产不部署）:       │  ① 生产对标底座（1:1 替代测试底座）: │
│    infra-nginx (:80/:2222 零生产) │    生产 DNS (PrivateZone/独立DNS)   │
│    GitLab EE · Nexus OSS          │    生产镜像库 (ACR/独立生产Harbor)  │
│  ② 测试底座（与生产 1:1 对标）:    │  ② 生产运行层 PROD:                 │
│    dnsmasq (27条) · Harbor        │    K3s prod (10.32/10.33)           │
│  ③ 非生产运行层 (DEV/SIT/FAT/UAT): │    Apollo PRO (:8605/:8615+独立DB)  │
│    K3s nonprod + LGT 栈           │    LGT 栈 + Grafana prod (:3000)    │
│    4 套独立中间件 ×5               │    生产独立中间件 ×1                 │
│    Apollo ×4 + ★Portal (10.31.0.6)│    WireGuard prod (10.31.0.0/24)    │
│    runner-nonprod +               │  ③ 安全边界（无 prod-infra-nginx）: │
│    ★runner-prod (10.31.0.5)       │    公网仅 TCP 80/443 + 1个隐身 UDP  │
│    WireGuard nonprod (10.21/24)   │    运维 WG 后 域名:端口 直连 UI      │
└─────────────────┬─────────────────┴──────────────────┬──────────────────┘
                  ▼                                    ▼
       DMZ edge-nginx (nonprod)             DMZ edge-nginx (prod)
       独立公网 IP / 非生产边界              独立公网 IP / 生产边界
```

> **核心隔离思想（云/机房无关）**：无论本地/非生产环境是自建还是上云，无论生产环境是自建还是上云，都必须严格遵循这套布局与隔离准则——测试域独有 `infra-nginx :80/2222` / GitLab / Nexus / Apollo Portal / 双 GitLab Runner；`dnsmasq` 与 `Harbor` 1:1 对标生产独立 DNS 与镜像仓库；生产域不部署 `infra-nginx`，对测试域**零反向依赖**（仅 `★runner-prod` 与 `★Apollo Portal` 唯二单向跨生产 WireGuard 通道）。详见 [架构蓝图](architecture-blueprint.md) 与 [生产上云参考](cloud-migration-reference.md)。

### 部署五阶段

```
阶段一: 全局基建      DNS → infra-nginx → GitLab/Nexus/Harbor (并行)
   ↓
阶段二: 配置中心      Apollo nonprod (10 容器，含全局单门户 Portal)
   ↓
阶段三: 非生产建设    中间件 ×4 → K3s nonprod → LGT nonprod → Runner → edge-nginx + WireGuard nonprod
   ↓
阶段四: 生产防线      PrivateZone + ACR + 生产中间件 → Apollo prod (3 容器) → K3s + LGT + WireGuard prod → Runner prod
   ↓
阶段五: 外网放行      edge-nginx prod (DMZ，按域名公开/白名单) → 公网 DNS → 全线贯通
```

---

## 快速开始

### 前置条件

每台服务器需要：

1. **Docker Engine 24+** 和 Docker Compose Plugin（新机器可用 `curl -fsSL https://get.docker.com | sh` 一键安装）
2. **内核参数**：`net.bridge.bridge-nf-call-iptables=1`、`net.ipv4.ip_forward=1`（详见 [部署原则](references/deployment-principles.md)）
3. **DNS 已配置** — 部署 `setup-dns` 后执行 `/setup-dns configure --dns-server <IP>` 配置每台机器解析
4. **SSH 加密接入与双域 WireGuard VPN** — 统一使用外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 完成 SSH 一机一密、`wg-easy:14` 多人分发、VPC 跳板网关、跨界最小权限白名单、2GB Swap 与失联应急方案

### 安装 Skills

```bash
# 批量安装
for d in setup-*/; do (cd "$d" && bash install.sh); done

# 或单独安装
cd setup-mysql && bash install.sh
```

### 部署命令

```bash
# 全局唯一 Skill（C 类）
/setup-dns start --host <IP> --user root --key ~/.ssh/id_rsa
/setup-infra-nginx start --host <IP> --user root --password <pwd>

# 环境级独立 Skill（A 类，必传 --env）
/setup-mysql start --env dev --host <IP> --user root --key ~/.ssh/id_rsa
/setup-redis start --env fat --host <IP> --user root --password <pwd>

# 域级共用 Skill（B 类）
/setup-k3s start --env nonprod --host <IP> --user root --key ~/.ssh/id_rsa
/setup-grafana start --env prod --host <IP> --user root --password <pwd>

# Apollo 合并部署（D 类）
/setup-apollo start --env nonprod --host <IP> --user root --key ~/.ssh/id_rsa  # 10 容器
/setup-apollo start --env prod    --host <IP> --user root --password <pwd>     # 3 容器
```

> **完整流程**（hosts.lan 规划、跨服务 `.env` 变量、五阶段编排）：见 [部署原则](references/deployment-principles.md) 和 [部署指南模板库](references/deployment-guide/)。
>
> **AI 决策上下文 + 跨服务参数表**：见 [CLAUDE.md](CLAUDE.md)。

---

## 服务概览

> 完整端口 / 域名 / 多环境部署次数详见 [CLAUDE.md 服务注册表](CLAUDE.md#服务注册表)。

| 分层 | 服务 | 用途 |
|------|------|------|
| **全局共享层（测试机房独有）** |||
| DNS | dnsmasq | 测试机房局域网 `*.renew.com` 域名解析（生产对标阿里云 PrivateZone） |
| 内部入口 | infra-nginx | 测试机房内部 Web UI 统一反代 + SSH/Docker stream 透传 + 非生产业务内网直达（不反代生产） |
| 研发支撑 | GitLab EE 17.8 | 代码托管 + CI/CD（企业版，含许可证激活） |
| 研发支撑 | Nexus 3.87 OSS | Maven 私有仓库 + Docker Registry |
| 研发支撑 | Harbor 2.12 | 测试环境 Docker 镜像仓库 + Trivy 漏洞扫描（生产对标阿里云 ACR） |
| **环境级独立层（每环境独立实例）** |||
| 数据存储 | MySQL 8.4 LTS | 业务主数据库（与 Apollo 专用 MySQL 完全分离；生产可选 RDS） |
| 数据存储 | Redis 8.0 | 缓存 / 分布式锁 / 会话；ACL 三类用户最小权限（生产可选 Tair） |
| 数据存储 | MongoDB 8.0 | 文档数据库；启用 `security.authorization` |
| 消息中间件 | RabbitMQ 4.0 | 异步消息 / Quorum Queue；内置 Prometheus 指标插件 |
| 服务治理 | Consul 1.20 | 服务注册与发现，作为 Prometheus consul_sd 源 |
| **域级共用层（nonprod 4 环境共用 + prod 独立）** |||
| 业务应用 | K3s v1.32 | 业务应用编排平台（前端 / Gateway / 微服务） |
| 可观测性 | OTel Collector 0.120 | Traces/Logs 统一接收网关 |
| 可观测性 | Tempo 2.7 | 分布式链路追踪后端 |
| 可观测性 | Loki 3.5 | 日志聚合后端，OTLP 原生接收 |
| 可观测性 | Prometheus v3.2 + Alertmanager v0.28 | 指标采集 + 告警；生产经 WireGuard 直连 `:9090` / `:9093` |
| 可观测性 | Grafana 11.4 | 统一可视化看板；生产经 WireGuard 直连 `grafana-prod.renew.com:3000` |
| 研发支撑 | GitLab Runner 17.8 | 均部署于测试机房；`runner-prod` 常驻生产 WireGuard 推 ACR 并发布生产 K3s |
| 接入层 | edge-nginx 1.27 | 公网业务流量入口（DMZ 区），按域名支持公开与渠道/后台 IP 白名单 |
| **安全接入层（外部公共技能）** |||
| 接入层 | SSH + WireGuard (`wg-easy` v14) | 由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担：测试（`10.21.0.0/24`）与生产（`10.31.0.0/24`）双域独立加密隧道、SSH 一机一密与跨界白名单 |
| **配置中心（D 类合并部署）** |||
| 服务治理 | Apollo 2.5.0 | nonprod 一次拉起 10 容器 + prod 一次拉起 3 容器；内置专用 MySQL |
| **业务接入指导（E 类）** |||
| 研发支撑 | setup-cicd | demo 端到端验证 + integrate.md 业务接入指南（不部署基础设施） |

---

## 安全加固检查清单

> 部署完成后逐项确认。核心原则：所有密码 `CHANGE_ME_*` 占位符必须替换；`.env` 已 `.gitignore` 禁止提交；公网入口仅 edge-nginx 且必须 HTTPS。

### 全局密码与凭据

- [ ] 所有 `CHANGE_ME_*` 密码占位符已按 `{服务缩写}{角色}_{16位随机}` 规则替换并记录在 `env/<service>.md`
- [ ] `.env` 文件未入 git（`.gitignore` 已含 `**/.env`）
- [ ] kubeconfig（`/etc/rancher/k3s/k3s.yaml`）禁止入 git，备份至安全位置

### 各服务安全要点

- [ ] **dnsmasq**：Web UI（:5380）生产环境关闭或限 IP；:53 防火墙仅允许局域网
- [ ] **infra-nginx / edge-nginx**：`infra-nginx` 仅服务测试机房内网（不含生产反代）；`edge-nginx` 配置 HTTPS（TLS 1.2+）+ HSTS + 限流 + 按域名公开/IP 白名单（前置 SLB/WAF 时开启 `real-ip.conf`）
- [ ] **WireGuard (`wg-easy`) & SSH 加密接入**（详见 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)）：阿里云生产安全组仅放行 `TCP 80/443` + 1 个高位隐身 UDP 端口，彻底封死公网 `22`/数据库/K3s；管理台 `:51821` 锁死 `127.0.0.1`；`runner-prod`（`10.31.0.5`）与 `Apollo Portal`（`10.31.0.6`）按最小端口白名单放行
- [ ] **GitLab**：默认禁用公开注册；首次登录修改 root 密码；许可证 Plan 验证为 `ultimate`；启用 SMTP
- [ ] **Nexus**：首次登录修改 admin 密码（`/nexus-data/admin.password`）；禁用匿名访问
- [ ] **Harbor**：修改 admin 密码；启用 Trivy 漏洞扫描；生产建议启用 HTTPS
- [ ] **MySQL**：root 限 localhost；exporter 仅 `PROCESS+REPLICATION CLIENT+SELECT`；3306 防火墙限应用网段
- [ ] **Redis**：ACL 三类用户（default/app/exporter），app 禁用 flushdb/shutdown 等危险命令；exporter 最小白名单
- [ ] **MongoDB**：启用 `security.authorization`；exporter 仅 `clusterMonitor + read on local`
- [ ] **RabbitMQ**：默认 guest 仅 localhost；自定义管理员；Quorum Queue 业务声明
- [ ] **Consul**：**生产环境必须开启 ACL** + Gossip 加密（`CONSUL_ENCRYPT_KEY`）
- [ ] **Apollo**：首次登录修改 Portal 默认密码（apollo/admin）；生产开启访问认证
- [ ] **Loki**：nonprod/prod 均为单租户独立实例，保持 `LOKI_AUTH_ENABLED=false`，通过内网安全组仅放行 OTel Collector 与 Grafana 访问 `:3100`
- [ ] **Grafana**：必须修改 `GRAFANA_ADMIN_PASSWORD`；生产建议 LDAP/OAuth；生产仅经生产 WireGuard 访问 `grafana-prod.renew.com:3000`
- [ ] **Prometheus / Alertmanager**：默认无认证；测试域经 `infra-nginx` 反代，生产域仅限 VPC 内网与生产 WireGuard 访问 `:9090` / `:9093`
- [ ] **Harbor / K3s**：生产建议用 Robot Account（只读）替代 admin 密码，存储在 namespace `harbor-registry` Secret

---

## 文档导航

| 文档 | 适合谁读 |
|------|---------|
| [CLAUDE.md](CLAUDE.md) | AI 决策上下文，含服务注册表、跨服务配置绑定、版本矩阵、四层域名规范 |
| [架构蓝图](architecture-blueprint.md) | 任何架构决策必读全文（最终权威） |
| [references/](references/) | 全套架构设计文档（按主题分类） |
| ↳ [部署原则](references/deployment-principles.md) | Docker / 内核参数 / Exporter 用户 / 密码生成规则 / 版本兼容踩坑 |
| ↳ [网络架构](references/network-architecture.md) | 双入口流量路径、DNS 解析机制、四层域名规范 |
| ↳ [配置参考](references/configuration-reference.md) | 跨节点连接清单、环境变量全表 |
| ↳ [可观测性数据流](references/observability-pipeline.md) | OTel→Tempo/Loki/Prometheus 数据流 + 双方案接入 + env 标签注入 |
| ↳ [请求生命周期](references/request-lifecycle.md) | 端到端案例（含多环境），新人入门 |
| ↳ [资源规划](references/resource-planning.md) | 资源估算、高可用演进、备份策略 |
| ↳ [部署指南模板库](references/deployment-guide/) | 五阶段 21 个 task 模板，按需生成 deployment-plan |
| [Spring Boot 接入](setup-cicd/actions/integrate.md) | 业务接入全套基础设施（双方案 + 关闭 OTel 三套示例） |
| [app.sh 部署规范](setup-gitlab-runner/references/app-sh-spec.md) | K8s 资源结构（Deployment/HPA/PDB/Service/Ingress/PVC） |

---

## Skill 清单

| Skill | 类别 | 用法 |
|-------|------|------|
| `setup-dns` | 网络基座（C 全局唯一） | `/setup-dns start \| stop \| status \| verify \| logs \| configure --dns-server <IP>` |
| `setup-infra-nginx` | 网络基座（C） | `/setup-infra-nginx start \| stop \| status \| verify \| logs` |
| `setup-gitlab` | 研发资产（C） | `/setup-gitlab start \| stop \| status \| verify \| logs \| activate \| create-user` |
| `setup-nexus` | 研发资产（C） | `/setup-nexus start \| stop \| status \| verify \| logs` |
| `setup-harbor` | 研发资产（C） | `/setup-harbor start \| stop \| status \| verify \| logs` |
| `setup-mysql` | 数据存储（A 环境级 ×5） | `/setup-mysql start --env <dev\|sit\|fat\|uat\|prod>` |
| `setup-redis` | 数据存储（A） | `/setup-redis start --env <env>` |
| `setup-mongodb` | 数据存储（A） | `/setup-mongodb start --env <env>` |
| `setup-rabbitmq` | 消息中间件（A） | `/setup-rabbitmq start --env <env>` |
| `setup-consul` | 服务治理（A） | `/setup-consul start --env <env>` |
| `setup-apollo` | 配置中心（D 合并 ×2） | `/setup-apollo start --env <nonprod\|prod>` |
| `setup-tempo` | 可观测性（B 域级 ×2） | `/setup-tempo start --env <nonprod\|prod>` |
| `setup-loki` | 可观测性（B） | `/setup-loki start --env <nonprod\|prod>` |
| `setup-prometheus` | 可观测性（B） | `/setup-prometheus start --env <nonprod\|prod>` |
| `setup-grafana` | 可观测性（B） | `/setup-grafana start --env <nonprod\|prod>` |
| `setup-otel-collector` | 可观测性（B） | `/setup-otel-collector start --env <nonprod\|prod>` |
| `setup-k3s` | 业务底座（B ×2） | `/setup-k3s start --env <nonprod\|prod>` |
| `setup-edge-nginx` | DMZ 入口（B ×2） | `/setup-edge-nginx start --env <nonprod\|prod> \| add-route --mode <public\|whitelist>` |
| `setup-gitlab-runner` | CI/CD 执行（B ×2） | `/setup-gitlab-runner start --env <nonprod\|prod> \| register \| verify \| unregister` |
| `setup-cicd` | 业务接入指导（E） | `/setup-cicd demo \| integrate`（不接受 `--env`） |

> **安全接入前置技能（外部公共仓库）**：SSH 一机一密、双域 WireGuard VPN（`wg-easy:14`）、VPC 跳板网关、跨界最小权限白名单、2GB Swap 与失联应急方案统一由 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担。

---

## 目录结构

```
tech-stack-setup/
├── CLAUDE.md                         ← AI 决策上下文（与 AGENTS.md 同步）
├── AGENTS.md                         ← AI 决策上下文
├── README.md                         ← 本文件
├── architecture-blueprint.md         ← 架构蓝图（最终权威，v2.0.0）
├── cloud-migration-reference.md      ← 生产上云自治方案（PrivateZone/ACR/双 WireGuard）
├── references/
│   ├── README.md                     ← 文档索引、分层架构图
│   ├── deployment-principles.md      ← 核心原则、前置准备、实战经验
│   ├── network-architecture.md       ← 网络拓扑、双 WireGuard、四层域名、DNS 解析
│   ├── configuration-reference.md    ← 跨节点连接清单
│   ├── observability-pipeline.md     ← OTel 数据流、双方案接入
│   ├── request-lifecycle.md          ← 请求穿越案例
│   ├── resource-planning.md          ← 资源估算、高可用、备份
│   ├── deployment-guide/             ← 五阶段 task 模板库
│   └── idc-legacy-reference/         ← 老机房历史参考与脱敏迁移脚本（非现行标准）
├── deployment-plan/                  ← 实际部署计划（动态生成产物）
├── env/                              ← 运行时密码本（禁止入 git）
└── setup-*/                          ← 20 个 skill（每个含 SKILL.md + actions/ + references/ + README.md + install.sh）
```
