# FinTech 级纯粹隔离微服务架构与投产方案

> **文档定位**：基于 `tech-stack-setup` 工程体系的企业级多环境隔离方案。本文档定义了从全局基础设施到生产投产的完整架构蓝图，覆盖组件分类、隔离策略、可观测性打标、安全加固与严格的部署顺序。
>
> **核心理念**：所有 `setup-*` 基础服务与中间件采用独立部署（物理机 / 虚拟机 / Docker Compose），`setup-k3s` 仅作为纯粹的"无状态业务应用运行底座"。

---

## 目录

- [第一部分：整体架构与组件拓扑](#第一部分整体架构与组件拓扑)
  - [1. 架构分层总览](#1-架构分层总览)
  - [2. 全局内网核心区](#2-全局内网核心区-global-internal-zone)
  - [3. 非生产环境域](#3-非生产环境域-non-production-domain)
  - [4. 生产环境域与外网入口](#4-生产环境域与外网入口-production--dmz-zone)
- [第二部分：Apollo 多环境配置中心架构](#第二部分apollo-多环境配置中心架构)
- [第三部分：域名寻址与网络架构](#第三部分域名寻址与网络架构)
- [第四部分：安全加固基线](#第四部分安全加固基线)
- [第五部分：严格部署与投产顺序](#第五部分严格部署与投产顺序)
- [附录 A：技术栈版本清单](#附录-a技术栈版本清单)
- [附录 B：setup-* Skill 与组件映射表](#附录-bsetup--skill-与组件映射表)

---

## 第一部分：整体架构与组件拓扑

### 1. 架构分层总览

整个基础设施划分为 **两大物理隔离域（非生产域 vs 生产域）** + **两条独立外网安全边界（DMZ + 双 WireGuard）**，遵循 **"云 / 机房无关的双域物理孤岛法则"** 与 **"计算/监控资源非生产可合用，数据/状态组件各环境彻底隔离"** 的核心策略。

> **核心设计哲学（无论自建机房还是上云，均严格遵循同一套布局）**：
>
> - **非生产域（测试机房 / 非生产 VPC）**：承载研发资产（`infra-nginx :80/2222` · `GitLab` · `Nexus` · 全局单门户 `Apollo Portal` · 双 `GitLab Runner`）、非生产底座（`dnsmasq` · `Harbor`）以及 `Dev / SIT / FAT / UAT` 4 套运行环境。
> - **生产域（阿里云生产 VPC / 独立生产机房）**：**始终是彻底自洽的“物理孤岛”**——**无论生产是上云还是自建机房**，都不部署 `infra-nginx`，都必须拥有自己独立的 **生产 DNS**（上云用阿里云 PrivateZone / 自建用独立生产 dnsmasq）、独立的 **生产镜像仓库**（上云用阿里云 ACR / 自建用独立生产 Harbor）、独立的 **生产 WireGuard VPN**，以及部署在生产运行层的 **`Apollo PRO`（Config `:8605` / Admin `:8615` + 独立 DB）**、生产 K3s、生产 LGT 监控栈与生产中间件。
> - **严格单向跨界（唯二受控通道，零反向依赖）**：非生产域 → 生产域**严格只有 2 个服务**（`gitlab-runner prod` 与 `Apollo Portal`），经生产 WireGuard 最小端口白名单单向放行；生产域 → 非生产域**永远为 0 个服务**。即便测试机房整体断电断网，生产业务运行、Pod 自愈扩容、运维排障与告警也 100% 不受影响。

```
┌──────────────────────────────────────────────────────────────────────────────┐
│           FinTech 级双域物理孤岛架构总览（自建机房 / 公有云通用布局）          │
├──────────────────────────────────────────────────────────────────────────────┤
│  外网/VPN 入口：                                                              │
│    测试边界: edge-nginx (nonprod) :443  |  WireGuard nonprod (10.21.0.0/24)  │
│    生产边界: edge-nginx (prod)    :443  |  WireGuard prod    (10.31.0.0/24)  │
│                                            (公网仅开 80/443 + 1个隐身 UDP)   │
├──────────────────────────────────────┬───────────────────────────────────────┤
│  非生产域（自建测试机房 10.20/16）    │  生产域（物理孤岛 10.30/16）          │
│                                      │  （阿里云 VPC 或独立生产机房）         │
│  ① 测试域独有（生产不部署）:          │                                       │
│    infra-nginx (:80/:2222 零生产规则) │  ① 生产对标底座（1:1 替代机房底座）:  │
│    GitLab EE · Nexus OSS             │    生产 DNS（阿里云 PrivateZone /      │
│                                      │            或独立生产 dnsmasq，13条） │
│  ② 测试底座（与生产 1:1 对标）:       │    生产镜像库（阿里云 ACR /            │
│    dnsmasq (hosts.lan 27条)          │              或独立生产 Harbor）      │
│    Harbor  (测试镜像仓库)            │                                       │
│                                      │  ② 生产域 PROD 运行层:                │
│  ③ 非生产域运行层 (DEV/SIT/FAT/UAT): │    K3s prod (Pod 10.32 / Svc 10.33)   │
│    K3s nonprod (Pod 10.22/Svc 10.23) │    Apollo PRO (:8605/:8615 + 独立DB)  │
│    LGT 栈 + Grafana nonprod          │    LGT 栈 + Grafana prod (:3000)      │
│    4 套独立中间件 (MySQL/Redis/      │    生产独立中间件 ×1 (RDS/MySQL ·     │
│      MongoDB/RabbitMQ/Consul ×4)     │      Redis · Mongo · RMQ · Consul ACL)│
│    Apollo Config/Admin ×4 + 非生产DB │                                       │
│    ★ Apollo Portal (单门户,10.31.0.6)│  ③ 方案 B 运维边界（无 infra-nginx）: │
│    runner-nonprod (tag: non-prod)    │    运维连生产 WG 后 域名:端口 直连 UI  │
│    ★ runner-prod  (放非生产域,       │    Alertmanager → 公网钉钉 / SMTP     │
│                    WG 10.31.0.5)     │                                       │
└──────────────────┬───────────────────┴──────────────────▲────────────────────┘
                   │  唯二受控单向跨界（生产→测试 = 0）    │
                   ├─► ★ runner-prod (10.31.0.5):         │
                   │     公网推生产 ACR + WG 仅放 :6443/:8605
                   └─► ★ Apollo Portal (10.31.0.6):       │
                         WG 仅放 :8605/:8615（管理 PRO）  │
```

#### 1.1 组件重新分类与隔离粒度速查表

按“物理归属与隔离粒度”将全部组件划分为 **4 类**（自建与上云保持完全一致的拓扑结构）：

| 分类 | 归属 | 实例数 | 组件 | 说明 |
|---|---|---|---|---|
| **① 非生产域独有** | 仅测试机房 / 非生产域 | 1 套（Runner 2 套） | `setup-infra-nginx (:80/:2222)` · `setup-gitlab` · `setup-nexus` · `Apollo Portal` · `setup-gitlab-runner (nonprod + prod)` | 生产域**不部署** `infra-nginx`、代码库、依赖私服或构建发布机；`runner-prod` 与 `Apollo Portal` 是唯二经生产 WG 单向连生产的跨界节点 |
| **② 双域 1:1 对标底座** | 测试 1 套 + 生产 1 套 | 各 1 套 | 测试：`setup-dns (dnsmasq)` · `setup-harbor`<br>生产：阿里云 PrivateZone（或独立生产 DNS）· 阿里云 ACR（或独立生产 Harbor） | 两域各自闭环解析与拉取镜像，生产对测试零反向依赖 |
| **③ 域级独立运行层** | 非生产 1 套 + 生产 1 套 | 2 套 | `setup-k3s` · `setup-otel-collector` · `setup-loki` · `setup-tempo` · `setup-prometheus` · `setup-grafana` · `setup-apollo (Config/Admin+DB)` · `setup-edge-nginx` | 非生产 4 环境共用一套（LGT 靠 `env` 标签隔离），生产物理孤岛独立一套（含生产运行层 `Apollo PRO :8605/:8615`）；双域 SSH 加密接入与 WireGuard VPN 由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担 |
| **④ 环境级彻底独立** | 5 环境各 1 套 | 5 套 | `setup-mysql` · `setup-redis` · `setup-mongodb` · `setup-rabbitmq` · `setup-consul` | Dev / SIT / FAT / UAT（非生产域）与 Prod（生产域）各自独立实例，无任何数据交集 |

> 各 Skill 的部署次数、`--env` 参数契约详见 [附录 B](#附录-bsetup--skill-与组件映射表)。

#### 1.2 方案 B 隔离边界：测试域 `infra-nginx` 不接触生产域，双 WireGuard 物理分权

非生产域的 `infra-nginx` **仅服务测试域内的研发资产（GitLab/Nexus/Harbor/DNS UI）与非生产域 UI（Apollo Portal、非生产 LGT/Consul/RabbitMQ UI、非生产业务域名内网直达）**，**绝不代理任何生产域服务或生产管理 UI**。

因此 **无论生产是上云还是自建机房，生产域内部都不部署 `infra-nginx`，测试域 `infra-nginx` 也不连生产网段**：

- **公网业务流量**：由 `edge-nginx (prod)` 在生产 DMZ 承接（独立公网 IP / 独立证书 / 防火墙仅放行 `TCP 80/443` + 1 个 WireGuard 隐身 UDP 端口），按域名区分公开业务与渠道 IP 白名单
- **生产内部解析**：由 **生产独立 DNS**（阿里云 PrivateZone，或自建生产独立 `dnsmasq`）承担，管理全部 13 条生产直连域名（`mysql-prod` / `mongodb-prod` / `rabbitmq-prod` / `grafana-prod` / `apollo-config-prod` 等）
- **生产运维接入（方案 B）**：测试域与生产域全面采用 **双 WireGuard VPN（由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 统一部署）** 物理隔离。普通研发/测试仅持有非生产 WireGuard；运维连入 **生产 WireGuard VPN**（自动推送生产 DNS，阿里云为 `100.100.2.136`）后，通过 `域名:端口` 直连生产管理台（如 `rabbitmq-prod.renew.com:15672`、`grafana-prod.renew.com:3000`、`consul-prod.renew.com:8500`）与 `kubectl`
- **唯二受控单向跨界节点（非生产域 → 生产域，再无第 3 个）**：
  1. **`gitlab-runner (prod)`**（部署于非生产域，常驻生产 WireGuard，忽略生产 DNS 推送）：本地拉取 GitLab 与 Nexus，镜像直推生产镜像仓库（阿里云 ACR / 独立生产 Harbor）；生产侧防火墙**仅放行访问生产 `k3s-prod:6443` 与 `apollo-config-prod:8605`**
  2. **全局 `Apollo Portal`**（部署于非生产域，统一单门户管理 DEV/SIT/FAT/UAT/PRO，宿主机常驻生产 WireGuard）：生产侧**仅放行访问生产 `apollo-config-prod:8605` 与 `apollo-admin-prod:8615`**；生产业务 Pod 启动时通过生产 DNS 直连生产运行层的 `apollo-config-prod:8605`，对非生产域零反向依赖

> 生产自治化与上云落地细节（PrivateZone / ACR / 双 WireGuard / 灾备 SOP）详见 [cloud-migration-reference.md](cloud-migration-reference.md)。

---

### 2. 测试域独有资产与双域对标底座

测试机房内的研发资产与内网代理属于**非生产域独有**（生产域不部署）；而 `dnsmasq` 与 `Harbor` 则是测试域的基础底座，与生产域的 **阿里云 PrivateZone（或独立生产 DNS）** 和 **阿里云 ACR（或独立生产 Harbor）** 形成 **1:1 对标**。

| **分类** | **服务组件** | **Skill** | **归属与对标关系** | **核心职责** |
|----------|-------------|-----------|-------------------|-------------|
| 测试域独有（内网入口） | infra-nginx | `setup-infra-nginx` | **测试域独有**（生产不部署） | 测试域内部 Web UI 反代（`:80`）、GitLab SSH 透传（`:2222`）及非生产业务内网直达；**零生产规则** |
| 测试域独有（研发资产） | GitLab EE | `setup-gitlab` | **测试域独有**（生产不部署） | 统一代码托管 + CI/CD 调度平台（`runner-prod` 在本地拉取代码） |
| 测试域独有（研发资产） | Nexus OSS | `setup-nexus` | **测试域独有**（生产不部署） | Maven/NPM 依赖包私服，加速编译构建（`runner-prod` 在本地下载依赖） |
| 双域 1:1 对标（DNS） | dnsmasq | `setup-dns` | **测试域底座 ↔ 对标生产 PrivateZone / 独立生产 DNS** | 测试域 `*.renew.com` 内部解析中心（`hosts.lan` 27 条精确 + 泛解析） |
| 双域 1:1 对标（镜像库） | Harbor | `setup-harbor` | **测试域底座 ↔ 对标生产阿里云 ACR / 独立生产 Harbor** | 测试域 Docker 容器镜像仓库（生产 K3s 绝不反向拉取测试 Harbor） |

---

### 3. 非生产环境域 (Non-Production Domain)

**适用环境**：`Dev` (开发)、`SIT` (系统测试)、`FAT` (功能/验收测试)、`UAT` (用户验收测试)

**核心策略**：底层计算集群与监控平台共用，但**核心中间件与业务数据 100% 物理/实例隔离**。

> **重要原则**：所有中间件（MySQL、Redis、MongoDB、RabbitMQ、Consul）均在 K3s **外部**以独立 Docker Compose 方式部署，与 K3s 无关。K3s 仅作为纯粹的无状态业务应用运行底座，只负责微服务代码的编排和运行。

#### 3.1 共用基础设施 (Shared Infrastructure)

| **组件** | **Skill** | **部署方式** | **隔离策略** |
|----------|-----------|-------------|-------------|
| K3s 集群 (非生产) | `setup-k3s` | 独立物理机/虚拟机 | 纯粹的业务应用运行底座，通过 K8s Namespace (`dev`, `sit`, `fat`, `uat`) 实现应用进程与网络边界的逻辑隔离 |
| Loki (日志) | `setup-loki` | K3s **外部**独立服务器 (Docker Compose) | 通过 `env={namespace}` 标签区分各环境日志 |
| Prometheus (指标) | `setup-prometheus` | K3s **外部**独立服务器 (Docker Compose) | 通过 `relabel_configs` 映射 namespace 为 `env` 标签 |
| Tempo (链路) | `setup-tempo` | K3s **外部**独立服务器 (Docker Compose) | 通过 OTel Collector 注入 `deployment.environment` 属性 |
| OTel Collector | `setup-otel-collector` | K3s **外部**独立服务器 (Docker Compose) | 统一遥测数据网关，为数据附加环境标签后分发 |
| Grafana | `setup-grafana` | K3s **外部**独立服务器 (Docker Compose) | 统一可视化看板，通过标签过滤不同环境数据 |
| GitLab Runner (non-prod) | `setup-gitlab-runner --env nonprod` | 非生产域独立节点 (Docker Compose) | 配置 `tag: non-prod`，本地拉取 GitLab / Nexus，镜像推测试 Harbor，发布至非生产 K3s |
| GitLab Runner (prod) ★跨界② | `setup-gitlab-runner --env prod` | **同样部署于非生产域独立节点** (常驻生产 WG `10.31.0.5`) | 配置 `tag: prod`，本地拉取 GitLab / Nexus，镜像直推生产 ACR（或独立生产 Harbor），经生产 WG 仅放行 `:6443/:8605` 执行生产发布 |

#### 3.2 环境级独立组件 (Environment-Specific Instances)

为 `Dev`、`SIT`、`FAT`、`UAT` **各自部署完全独立的一套**中间件，**全部在 K3s 外部以 Docker Compose 独立部署**：

| **组件** | **Skill** | **部署方式** | **Dev 实例** | **SIT 实例** | **FAT 实例** | **UAT 实例** |
|----------|-----------|-------------|-------------|-------------|-------------|-------------|
| MySQL (业务) | `setup-mysql` | K3s 外部独立 Docker Compose | ✅ 独立 | ✅ 独立 | ✅ 独立 | ✅ 独立 |
| Redis | `setup-redis` | K3s 外部独立 Docker Compose | ✅ 独立 | ✅ 独立 | ✅ 独立 | ✅ 独立 |
| MongoDB | `setup-mongodb` | K3s 外部独立 Docker Compose | ✅ 独立 | ✅ 独立 | ✅ 独立 | ✅ 独立 |
| RabbitMQ | `setup-rabbitmq` | K3s 外部独立 Docker Compose | ✅ 独立 | ✅ 独立 | ✅ 独立 | ✅ 独立 |
| Consul | `setup-consul` | K3s 外部独立 Docker Compose | ✅ 独立 | ✅ 独立 | ✅ 独立 | ✅ 独立 |

> **隔离保证**：
>
> - **中间件与 K3s 完全解耦**：所有中间件以独立 Docker Compose 部署在 K3s 外部的物理机/虚拟机上，K3s 中的业务 Pod 通过 DNS 域名直连中间件（如 `mysql-dev.renew.com:3306`）
> - 每环境的业务 MySQL 是**完全独立的**物理/虚拟实例，与 Apollo 专用 MySQL 无关
> - Consul 各环境独立实例，避免服务注册信息交叉污染

#### 3.3 Apollo 配置体系 (非生产)

Apollo 配置中心采用 **一次到位合并部署** 策略：Portal、Apollo 专用 MySQL、四环境 Config/Admin Service 全部由 `setup-apollo --env nonprod` 一个命令拉起（共 10 个容器），避免将 MySQL 与应用拆成两步部署带来的协调成本。

| **组件** | **Skill** | **部署方式** | **说明** |
|----------|-----------|-------------|------|
| Apollo 专用 MySQL (非生产) | `setup-apollo --env nonprod` 内置 | 同一 Docker Compose 编排 | 存放 `ApolloPortalDB` + 各测试环境的 `ApolloConfigDB_{env}`，与业务 MySQL（`setup-mysql`）完全独立 |
| Apollo Portal | `setup-apollo --env nonprod` 内置 | 同一 Docker Compose 编排 | 统一配置中心前端管理门户 (:8070)，管理所有环境的配置 |
| Apollo Config Service (×4) | `setup-apollo --env nonprod` 内置 | 同一 Docker Compose 编排 | 各环境独立容器：Dev :8601 / SIT :8602 / FAT :8603 / UAT :8604 |
| Apollo Admin Service (×4) | `setup-apollo --env nonprod` 内置 | 同一 Docker Compose 编排 | 各环境独立容器：Dev :8611 / SIT :8612 / FAT :8613 / UAT :8614 |

> **关键设计**：Apollo 的数据库采用"物理实例隔离 + 逻辑库分离"的混合策略：
>
> - 非生产环境的 Apollo 配置库（`ApolloConfigDB_dev/sit/fat/uat`）共用一个 Apollo 专用 MySQL 实例，但各自独立 Schema
> - 生产环境的 Apollo 配置库（`ApolloConfigDB_prod`）使用**完全独立**的生产 Apollo 专用 MySQL 实例（见 4.3 生产 Apollo 配置体系）
> - Apollo Config + Admin Service 各环境独立容器，连接 Apollo 专用 MySQL (非生产) 中**各自对应的独立 Schema**
> - **Apollo MySQL 由 `setup-apollo` 内置管理**，不通过 `setup-mysql` 单独部署；`setup-mysql` 仅负责业务 MySQL ×5 套

#### 3.4 外网边界 (非生产 DMZ)

承接 dev/sit/fat/uat 四套环境的外网业务流量入口。

| **组件** | **Skill** | **部署位置** | **职责** |
|----------|-----------|-------------|---------|
| edge-nginx (非生产) | `setup-edge-nginx --env nonprod` | 非生产域 DMZ（独立公网 IP） | 将 `{project}.{env}.web/api.renew.com` 路由至 K3s 非生产集群 |
| WireGuard VPN (非生产) | 外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | 测试机房边缘节点（独立 UDP 端口） | 供研发/测试/运维接入测试机房内网（`10.21.0.0/24`），自动推送机房 `dnsmasq` 解析 `*.renew.com` |

> **访问控制**：edge-nginx 支持公开访问或 IP 白名单（按域名精确配置），仅支持 HTTPS（HTTP 自动 301 重定向）。普通研发/测试仅持有非生产 WireGuard 配置，物理隔离于生产 VPC。

---

### 4. 生产环境域与外网入口 (Production & DMZ Zone)

**适用环境**：`Prod` (生产)

**核心策略**：真正的"物理孤岛"（无论是阿里云生产 VPC 还是独立自建生产机房，均严格采用同一套隔离布局），与非生产域**无任何反向依赖**。生产内部解析使用 **独立生产 DNS**（上云用阿里云 PrivateZone / 自建用独立生产 dnsmasq），业务镜像使用 **独立生产镜像仓库**（上云用阿里云 ACR / 自建用独立生产 Harbor），运维接入使用独立 **生产 WireGuard VPN**，不部署 `infra-nginx`。

#### 4.1 生产独立基础设施

| **组件** | **Skill** | **部署方式** | **关键要求** |
|----------|-----------|-------------|-------------|
| 生产 DNS | 阿里云 PrivateZone / 独立生产 `setup-dns` | 绑定生产 VPC / 独立生产机房 | 接管生产域 13 条 `*.renew.com` 内网解析，彻底独立于测试域 `dnsmasq` |
| 生产镜像仓库 | 阿里云 ACR / 独立生产 `setup-harbor` | 云托管 / 独立生产机房 | 生产 K3s 仅从生产镜像仓库拉取镜像，绝不反向拉取测试域 Harbor |
| K3s 集群 (生产) | `setup-k3s --env prod` | 隔离生产独立节点 | 纯净生产计算底座（`10.32/10.33`），CoreDNS 转发 `.renew.com` 至生产 DNS（阿里云为 `100.100.2.136`） |
| Loki (生产) | `setup-loki --env prod` | 生产专属独立服务器 | 单租户独立实例（`LOKI_AUTH_ENABLED=false`），安全组隔离 |
| Prometheus (生产) | `setup-prometheus --env prod` | 生产专属独立服务器 | 专属生产监控指标采集；运维连生产 WireGuard 后通过 `prometheus-prod.renew.com:9090` 访问 |
| Tempo (生产) | `setup-tempo --env prod` | 生产专属独立服务器 | 专属生产链路追踪 |
| OTel Collector (生产) | `setup-otel-collector --env prod` | 生产专属独立服务器 | 生产遥测数据网关 |
| Grafana (生产) | `setup-grafana --env prod` | 生产专属独立服务器 | 生产专属监控看板；运维连生产 WireGuard 后通过 `grafana-prod.renew.com:3000` 访问 |
| WireGuard VPN (生产) | 外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | 生产边缘独立节点 | 隐身 UDP 入口（`10.31.0.0/24`），推送生产 DNS；公网彻底封死 `22` / 数据库 / K3s `:6443` |

> **说明**：`GitLab Runner (prod)` 部署在**非生产域（测试机房）**而非生产域内（见 3.1 节），通过生产 WireGuard（固定 IP `10.31.0.5`，生产侧仅放行 `:6443` 与 `:8605`）单向发布生产，生产域内部无需部署代码/构建/发布机。

#### 4.2 生产独立中间件（物理隔离）

初期与测试环境保持一致，采用**单实例 Docker Compose** 部署，确保部署流程统一、快速交付。后续可根据业务量级逐步演进为高可用架构。

| **组件** | **Skill** | **部署方式** | **部署要求** |
|----------|-----------|-------------|-------------|
| MySQL (Prod 业务) | `setup-mysql` | K3s 外部独立 Docker Compose | 生产专属独立实例，与非生产完全物理隔离 |
| Redis (Prod) | `setup-redis` | K3s 外部独立 Docker Compose | 生产专属独立实例 |
| MongoDB (Prod) | `setup-mongodb` | K3s 外部独立 Docker Compose | 生产专属独立实例 |
| RabbitMQ (Prod) | `setup-rabbitmq` | K3s 外部独立 Docker Compose | 生产专属独立实例 |
| Consul (Prod) | `setup-consul` | K3s 外部独立 Docker Compose | 生产专属独立实例 |

> **后续高可用演进建议**（当前暂不实施，待业务量级增长后按需升级）：
>
> | 组件 | 高可用方案 | 收益 |
> |------|-----------|------|
> | MySQL | 主从架构 + `innodb_buffer_pool_size = 物理内存 70%` | 读写分离、故障自动切换 |
> | Redis | Sentinel 哨兵模式 或 Cluster 集群模式 | 自动故障转移、水平扩展 |
> | MongoDB | 副本集 (Replica Set) | 数据冗余、自动选主 |
> | RabbitMQ | 集群模式 + Quorum Queue | 消息持久化、节点容灾 |
> | Consul | 3 节点集群 + ACL 开启 | Raft 共识、安全准入 |

#### 4.3 生产 Apollo 配置体系

生产 Apollo 同样采用 **一次到位合并部署**：由 `setup-apollo --env prod` 一个命令在生产网段拉起生产 Apollo 专用 MySQL + 生产 Config + 生产 Admin（共 3 个容器）。

| **组件** | **Skill** | **部署方式** | **说明** |
|----------|-----------|-------------|------|
| Apollo 专用 MySQL (生产) | `setup-apollo --env prod` 内置 | 同一 Docker Compose 编排 | 生产环境专属独立数据库实例，存放 `ApolloConfigDB_prod`，与非生产 Apollo MySQL 完全物理隔离 |
| Apollo Config Service (Prod) | `setup-apollo --env prod` 内置 | 同一 Docker Compose 编排 | 生产专属 Config Service (:8605)，连接生产 Apollo 专用 MySQL |
| Apollo Admin Service (Prod) | `setup-apollo --env prod` 内置 | 同一 Docker Compose 编排 | 生产专属 Admin Service (:8615) |

> **跨网段挂载**：在非生产域的 Apollo Portal 中配置生产环境的 Meta Server 路由（`PRO` 环境指向生产 Config Service 地址），使 Portal 可统一管理生产配置，但**后端数据完全分离**。

#### 4.4 外网边界 (生产 DMZ)

| **组件** | **Skill** | **部署位置** | **职责** |
|----------|-----------|-------------|---------|
| edge-nginx (生产) | `setup-edge-nginx --env prod` | 生产域 DMZ 独立机房 | 拥有专属公网 IP，将 `{project}.prod.web/api.renew.com` 路由至 K3s 生产集群，与非生产网关物理隔离 |

> **访问控制**：支持公开访问或 IP 白名单（按域名精确配置）。仅支持 HTTPS，HTTP 自动 301 重定向。

---

## 第二部分：Apollo 多环境配置中心架构

### 整体架构

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                        Apollo 配置中心 — 全局架构                            │
├─────────────────────────────────────────────────────────────────────────────┤
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │                 Apollo Portal (全局唯一)                             │   │
│  │                 :8070 统一配置管理 UI                                │   │
│  │                                                                     │   │
│  │  apollo.portal.envs = dev,sit,fat,uat,pro                          │   │
│  │  apollo.portal.meta.servers = {                                     │   │
│  │    "DEV": "http://apollo-config-dev:8080",                         │   │
│  │    "SIT": "http://apollo-config-sit:8080",                         │   │
│  │    "FAT": "http://apollo-config-fat:8080",                         │   │
│  │    "UAT": "http://apollo-config-uat:8080",                         │   │
│  │    "PRO": "http://apollo-config-prod.renew.com:8605"  ← 经生产 WG    │   │
│  │  }                                                                  │   │
│  └──────────────────────────────┬──────────────────────────────────────┘   │
│                                 │                                          │
│         ┌───────────────────────┴───────────────────────────┐              │
│         ▼                                                   ▼              │
│  ┌──────────────────────────────┐  ┌───────────────────────────────────┐  │
│  │  Apollo 专用 MySQL (非生产)  │  │  Apollo 专用 MySQL (生产)         │  │
│  │                              │  │                                   │  │
│  │  Schema:                     │  │  Schema:                          │  │
│  │    ApolloPortalDB            │  │    ApolloConfigDB_prod            │  │
│  │    ApolloConfigDB_dev        │  │                                   │  │
│  │    ApolloConfigDB_sit        │  │  ★ 完全独立物理实例               │  │
│  │    ApolloConfigDB_fat        │  │  ★ 生产 VPC 部署                  │  │
│  │    ApolloConfigDB_uat        │  │                                   │  │
│  └──────────────────────────────┘  └───────────────────────────────────┘  │
│                                                                             │
│  ┌─────────────────────────────────────────────────────────────────────┐   │
│  │                    Config + Admin Service 分布                       │   │
│  │                                                                     │   │
│  │  非生产区（各环境独立实例）:                                         │   │
│  │    DEV:  Config :8601 + Admin :8611 → ApolloConfigDB_dev            │   │
│  │    SIT:  Config :8602 + Admin :8612 → ApolloConfigDB_sit            │   │
│  │    FAT:  Config :8603 + Admin :8613 → ApolloConfigDB_fat            │   │
│  │    UAT:  Config :8604 + Admin :8614 → ApolloConfigDB_uat            │   │
│  │                                                                     │   │
│  │  生产区（独立实例，不经过测试机房 infra-nginx）:                      │   │
│  │    PROD: Config :8605 + Admin :8615 → ApolloConfigDB_prod           │   │
│  │          ★ 部署在生产 VPC，业务 Pod 经 PrivateZone 直连 :8605        │   │
│  └─────────────────────────────────────────────────────────────────────┘   │
└─────────────────────────────────────────────────────────────────────────────┘
```

### Spring Boot 接入

| 环境 | `apollo.meta` | 来源 |
|------|---------------|------|
| dev | `http://apollo-config-dev.renew.com` | 测试机房 infra-nginx 代理 |
| sit | `http://apollo-config-sit.renew.com` | 测试机房 infra-nginx 代理 |
| fat | `http://apollo-config-fat.renew.com` | 测试机房 infra-nginx 代理 |
| uat | `http://apollo-config-uat.renew.com` | 测试机房 infra-nginx 代理 |
| prod | `http://apollo-config-prod.renew.com:8605` | 生产 PrivateZone 直连（Portal / Runner 经生产 WireGuard 同样直连 `:8605`） |

> CI/CD 部署时 `app.sh` 自动注入 `apollo.meta`（非生产走 infra-nginx `:80`，生产直连 `:8605`）。全局单门户 `apollo.renew.com` 宿主机常驻生产 WireGuard（生产侧仅放行 `:8605` 和 `:8615`），开启严格 RBAC 控制 PRO 环境变更权限。

### Apollo 环境命名约定

| 环境 | Apollo 内置名 | 容器后缀 | 数据库 Schema | 说明 |
|------|-------------|---------|-------------|------|
| 开发 | DEV | dev | ApolloConfigDB_dev | — |
| 系统测试 | SIT | sit | ApolloConfigDB_sit | Apollo 2.5.0 中 FWS 不可用（硬编码映射 FWS→FAT），改用 SIT |
| 功能测试 | FAT | fat | ApolloConfigDB_fat | — |
| 验收测试 | UAT | uat | ApolloConfigDB_uat | — |
| 生产 | **PRO** | **prod** | ApolloConfigDB_prod | Portal 配置中 JSON key 为 `PRO`，容器名为 `apollo-config-prod` |

---

## 第三部分：域名寻址与网络架构

### 域名分类体系

所有内部服务统一使用 `*.renew.com` 域名进行通信。根据服务的部署范围，域名命名分为以下四层：

| **域名层级** | **命名规范** | **示例** | **解析方式** | **适用组件** |
|-------------|---------|---------|-------------|-------------|
| ① 全局唯一 | `{service}.renew.com` | `gitlab.renew.com`、`nexus.renew.com`、`harbor.renew.com`、`dns.renew.com` | 机房泛解析 → infra-nginx | 仅测试机房一套：DNS、infra-nginx、GitLab、Nexus、Harbor |
| ② 域级直连（非生产） | `{service}-nonprod.renew.com` | `otel-nonprod.renew.com`、`loki-nonprod.renew.com`、`prometheus-nonprod.renew.com`、`alertmanager-nonprod.renew.com` | 机房 **hosts.lan** 精确匹配 | 非生产 Pod / 服务直连数据端口 |
| ② 域级共用 UI（非生产） | `{service}-nonprod-ui.renew.com` | `grafana-nonprod-ui.renew.com`、`prometheus-nonprod-ui.renew.com`、`alertmanager-nonprod-ui.renew.com` | 机房泛解析 → infra-nginx | 非生产浏览器管理 UI |
| ② 域级直连（生产） | `{service}-prod.renew.com` | `otel-prod.renew.com:4317`、`grafana-prod.renew.com:3000`、`prometheus-prod.renew.com:9090`、`alertmanager-prod.renew.com:9093` | **阿里云 PrivateZone** | 生产 VPC 内 Pod 直连数据端口 + 运维连生产 WireGuard 后带端口访问 UI（不经 infra-nginx） |
| ③ 全局单门户 | `apollo.renew.com` | `apollo.renew.com` | 机房泛解析 → infra-nginx | 全局唯一 Apollo Portal（统一管理 DEV/SIT/FAT/UAT/PRO） |
| ④ 环境级直连 | `{service}-{env}.renew.com` | `mysql-dev.renew.com:3306`、`rabbitmq-prod.renew.com:5672`、`mongodb-prod.renew.com:27017` | 非生产：**hosts.lan**<br>生产：**PrivateZone** | Pod 直连中间件数据端口；生产运维连生产 WireGuard 后通过 `rabbitmq-prod.renew.com:15672` / `consul-prod.renew.com:8500` 访问管理 UI |
| ④ 环境级 Web UI（非生产） | `{service}-{env}-ui.renew.com` | `consul-dev-ui.renew.com`、`rabbitmq-fat-ui.renew.com` | 机房泛解析 → infra-nginx | 非生产 4 环境 Consul UI、RabbitMQ UI |
| ④ Apollo Config | `apollo-config-{env}.renew.com` | 非生产：`apollo-config-fat.renew.com`<br>生产：`apollo-config-prod.renew.com:8605` | 非生产：infra-nginx<br>生产：**PrivateZone**（机房 hosts.lan 同步登记供 Portal/Runner 经生产 WG 直连） | 各环境 Apollo Config Service |
| ④ 业务应用 | `{project}.{env}.{type}.renew.com` | `zoro.fat.web.renew.com`、`gateway.prod.api.renew.com` | 公网：`edge-nginx` → K3s<br>测试内网：`infra-nginx` → K3s nonprod | K3s 中的微服务，`type` 为 `web` 或 `api`（生产业务不走测试机房 infra-nginx） |

> **速查口诀**：
> - **测试机房**：Pod 直连数据端口写入 `dnsmasq` `hosts.lan`（共 27 条）；Web UI 域名走泛解析 → `infra-nginx` 反代。
> - **生产 VPC（方案 B）**：不部署 `prod-infra-nginx`，也不用测试机房 `infra-nginx` 反代生产；全部 13 条生产域名统一登记在 **阿里云 PrivateZone**，Pod 直连数据端口，运维连 **生产 WireGuard VPN** 后通过 `域名:端口` 直连管理 UI。

### 全域私网网段与双 WireGuard 规划

为确保测试机房、阿里云生产 VPC、双 WireGuard VPN、K3s 集群之间永不路由冲突，统一规划连续私网 CIDR：

| 区域 | 用途 | 推荐网段 | 说明 |
|---|---|---|---|
| **自建测试机房** | 机房服务器内网 | `10.20.0.0/16` | 全局共享层 + NonProd 全部宿主机/VM |
| | 测试 WireGuard 客户端池 | `10.21.0.0/24` | 由 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 部署，推送机房 `dnsmasq` DNS，仅通 `10.20.0.0/16` |
| | 测试 K3s Pod / Service CIDR | `10.22.0.0/16` / `10.23.0.0/16` | 显式传入 `--cluster-cidr` / `--service-cidr` |
| **阿里云生产 VPC** | 生产 VPC 内网 | `10.30.0.0/16` | 生产 K3s / 中间件 / LGT / Apollo prod / RDS |
| | 生产 WireGuard 客户端池 | `10.31.0.0/24` | 由 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 部署，推送 PrivateZone `100.100.2.136`（`100.100.2.136/32` 纳入 `AllowedIPs`） |
| | 生产 K3s Pod / Service CIDR | `10.32.0.0/16` / `10.33.0.0/16` | 与测试域完全错开 |
| **跨界白名单节点** | `gitlab-runner (prod)` | 固定 WG IP `10.31.0.5` | 常驻连接生产 WireGuard（忽略生产 DNS 推送），生产侧防火墙仅放行 `k3s-prod:6443` + `apollo-config-prod:8605` |
| | 全局 `Apollo Portal` 宿主机 | 固定 WG IP `10.31.0.6` | 常驻连接生产 WireGuard（忽略生产 DNS 推送），生产侧防火墙仅放行 `apollo-config-prod:8605` + `apollo-admin-prod:8615` |

### 多环境域名规划

在多环境隔离架构中，测试机房 `hosts.lan` 与阿里云生产 `PrivateZone` 各自维护本域域名：

```
# ================================================================
# 一、测试机房 dnsmasq hosts.lan（共 27 条）
#     仅维护测试机房直连数据端口 + 跨界单向直连 apollo-config-prod
# ================================================================

# ④ 非生产环境级直连（5 服务 × 4 环境 = 20 条：dev / sit / fat / uat）
10.20.x.x   mysql-{dev,sit,fat,uat}.renew.com         # :3306
10.20.x.x   redis-{dev,sit,fat,uat}.renew.com         # :6379
10.20.x.x   mongodb-{dev,sit,fat,uat}.renew.com       # :27017
10.20.x.x   rabbitmq-{dev,sit,fat,uat}.renew.com      # :5672
10.20.x.x   consul-{dev,sit,fat,uat}.renew.com        # :8500

# ② 非生产域级直连（6 条）
10.20.x.x   otel-nonprod.renew.com                    # :4317 / :4318
10.20.x.x   loki-nonprod.renew.com                    # :3100
10.20.x.x   tempo-nonprod.renew.com                   # :14317 / :14318 / :3200
10.20.x.x   prometheus-nonprod.renew.com              # :9090
10.20.x.x   alertmanager-nonprod.renew.com            # :9093
10.20.x.x   k3s-nonprod.renew.com                     # :8083

# 跨界单向直连（1 条，仅 Apollo Portal 与 runner-prod 宿主机经生产 WG 路由可达）
10.30.x.x   apollo-config-prod.renew.com              # :8605

# ================================================================
# 二、阿里云生产 PrivateZone（绑定生产 VPC，共 13 条，方案 B）
#     全部解析至生产 VPC 内网 IP；运维连生产 WireGuard 后域名+端口直连 UI
# ================================================================
10.30.x.x   mysql-prod.renew.com                      # :3306（或 CNAME 至 RDS 内网域名）
10.30.x.x   redis-prod.renew.com                      # :6379（或 CNAME 至 Tair 内网域名）
10.30.x.x   mongodb-prod.renew.com                    # :27017
10.30.x.x   rabbitmq-prod.renew.com                   # :5672 AMQP / :15672 UI / :15692 Metrics
10.30.x.x   consul-prod.renew.com                     # :8500 API & UI
10.30.x.x   otel-prod.renew.com                       # :4317 / :4318
10.30.x.x   loki-prod.renew.com                       # :3100
10.30.x.x   tempo-prod.renew.com                      # :14317 / :14318 / :3200
10.30.x.x   prometheus-prod.renew.com                 # :9090 API & UI
10.30.x.x   alertmanager-prod.renew.com               # :9093 API & UI
10.30.x.x   grafana-prod.renew.com                    # :3000 生产看板 UI
10.30.x.x   k3s-prod.renew.com                        # :6443 / :8083
10.30.x.x   apollo-config-prod.renew.com              # :8605
```

### DNS 解析链路

```
K3s Pod 查询 mysql-dev.renew.com
    │
    ▼
K3s CoreDNS（匹配 .renew.com）
    │
    ▼
转发到 dnsmasq (:53)
    │
    ▼
hosts.lan 精确匹配 → 返回 Dev MySQL IP
```

### 流量入口分离架构

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                          双入口 + 多环境路由                                 │
│                                                                             │
│  ┌───────────────────────────────────────────────────────────────────────┐ │
│  │  公网流量 (DMZ 入口 - 物理隔离双节点)                                  │ │
│  │                                                                       │ │
│  │  用户 → 公网 DNS → edge-nginx (nonprod) :443                         │ │
│  │     (解析至非生产独立公网IP)                                          │ │
│  │         ├─ *.dev/sit/fat/uat.web.renew.com → K3s Traefik:8083        │ │
│  │         └─ *.dev/sit/fat/uat.api.renew.com → K3s Traefik:8083        │ │
│  │                    (后端: k3s-nonprod.renew.com:8083)                  │ │
│  │                                                                       │ │
│  │  用户 → 公网 DNS → edge-nginx (prod) :443                            │ │
│  │     (解析至生产专属公网IP)                                            │ │
│  │         ├─ *.prod.web.renew.com → K3s Traefik:8083                   │ │
│  │         └─ *.prod.api.renew.com → K3s Traefik:8083                   │ │
│  │                    (后端: k3s-prod.renew.com:8083)                     │ │
│  │                                                                       │ │
│  │  访问控制: 公开 / IP 白名单                                            │ │
│  └───────────────────────────────────────────────────────────────────────┘ │
│                                                                             │
│  ┌───────────────────────────────────────────────────────────────────────┐ │
│  │  内网流量 (infra-nginx 入口)                                           │ │
│  │                                                                       │ │
│  │  开发者 → dnsmasq 泛解析 → infra-nginx :80                                    │ │
│  │           ├─ {service}.renew.com → 全局服务 (如 gitlab/nexus/harbor)          │ │
│  │           ├─ {service}-nonprod-ui.renew.com → 域级共用 UI (如 grafana-nonprod-ui) │ │
│  │           ├─ {service}-{env}-ui.renew.com → 环境级 UI (如 consul-dev-ui)      │ │
│  │           ├─ *.{env}.web.renew.com → 非生产 K3s Ingress                       │ │
│  │           └─ *.{env}.api.renew.com → 非生产 K3s Ingress                       │ │
│  └───────────────────────────────────────────────────────────────────────┘ │
│                                                                             │
│  ┌───────────────────────────────────────────────────────────────────────┐ │
│  │  TCP 透传 (infra-nginx stream 块)                                     │ │
│  │                                                                       │ │
│  │  :2222 → GitLab SSH                                                   │ │
│  │  :8082 → Nexus Docker Registry                                        │ │
│  └───────────────────────────────────────────────────────────────────────┘ │
└─────────────────────────────────────────────────────────────────────────────┘
```

### 流量链路详情与环境对比

#### 1. 测试环境流量路径

**公网流量路径**：

```text
  公网用户
      │
      ▼
  公网 DNS 解析 *.fat.web.renew.com
      │
      ▼
  edge-nginx (nonprod) :443 — DMZ 公网入口
      │
      │  后端配置：k3s-nonprod.renew.com:8083
      │  （这个域名由公网 DNS 或内网 DNS 解析）
      │
      ▼
  K3s 集群节点 IP
      │
      ▼
  K3s Traefik Ingress :8083 — K3s 内部网关
      │
      ▼
  Pod (业务微服务)
```

**内网流量路径**：

```text
内网开发者
      │
      ▼
  内网 DNS (dnsmasq) 解析 *.fat.web.renew.com
      │
      ▼
  infra-nginx :80 — 内网入口
      │
      │  后端配置：k3s-nonprod.renew.com:8083
      │
      ▼
  K3s Traefik Ingress :8083
      │
      ▼
  Pod
```

#### 2. 生产环境流量路径

**公网流量路径**：

```text
  公网用户
      │
      ▼
  公网 DNS 解析 *.prod.web.renew.com
      │
      ▼
  edge-nginx (prod) :443 — DMZ 公网入口
      │
      │  后端配置：k3s-prod.renew.com:8083
      │  （由生产网段 DNS 或公网 DNS 解析）
      │
      ▼
  生产 K3s 集群节点 IP
      │
      ▼
  K3s Traefik Ingress :8083 — K3s 内部网关
      │
      ▼
  Pod (生产微服务)
```

#### 3. 生产与测试网关对比总结

| 项目 | 测试环境 | 生产环境 |
|------|---------|----------|
| **edge-nginx 实例** | tech-edge-nginx-nonprod | tech-edge-nginx-prod |
| **处理域名** | `*.dev/sit/fat/uat.web/api` | `*.prod.web/api` |
| **K3s 后端** | k3s-nonprod.renew.com:8083（非生产 K3s） | k3s-prod.renew.com:8083（生产 K3s） |
| **DNS 解析** | 公网 DNS 或内网 DNS | 公网 DNS 或生产网段 DNS |
| **SSL 证书** | 测试证书 | 生产证书 |
| **部署阶段** | 阶段三（可选） | 阶段五（必须） |

> **访问控制**：edge-nginx 非生产/生产两实例均支持公开访问或 IP 白名单配置，按域名级别精确控制。

---

## 第四部分：安全加固基线

### 全局安全原则

| **原则** | **措施** |
|----------|---------|
| 网络隔离 | 生产环境与非生产环境网络物理隔离，无任何互通路径 |
| 最小权限 | 所有 Exporter 使用专用监控用户，仅授予只读权限 |
| 密码管理 | 按 `{服务缩写}{角色}_{16位随机}` 规则生成，记录在 `env/{service}.md` |
| 配置安全 | `.env` 文件不提交 Git，包含敏感信息的模板使用 `${VAR}` 占位符 |
| 入口安全 | 公网入口仅 edge-nginx，必须配置 HTTPS (TLS 1.2+)，启用限流 |

### 组件级安全配置

| **组件** | **安全要点** |
|----------|-------------|
| dnsmasq | Web UI (5380) 仅调试用，生产关闭或限 IP；53 端口防火墙仅允许局域网 |
| Redis | ACL 规则文件禁用 `CONFIG`、`DEBUG`、`FLUSHALL` 等危险命令 |
| MySQL | Exporter 专用用户仅 PROCESS + REPLICATION CLIENT + SELECT |
| MongoDB | 启用 `security.authorization`，Exporter 用户仅 clusterMonitor + read |
| Consul | 生产环境开启 ACL (`CONSUL_ACL_ENABLE=true`) |
| RabbitMQ | 默认 guest 账户已禁用，必须配置自定义管理员 |
| Apollo | 生产环境开启 Portal 访问认证，限制配置变更权限 |
| Loki | nonprod/prod 均单租户独立部署，保持 `auth_enabled: false`，通过 VPC 安全组仅对 OTel Collector 和 Grafana 放行 `:3100` |
| Grafana | 修改默认 admin 密码，生产建议 LDAP/OAuth 认证；生产仅经生产 WireGuard 访问 `grafana-prod.renew.com:3000` |
| Prometheus | 默认无认证，测试域经 `infra-nginx` 访问，生产域仅限生产 VPC 内网与生产 WireGuard 访问 `:9090` |
| infra-nginx | 仅部署于测试机房内网，不反代任何生产服务；限制来源 IP 仅允许机房内网/测试 WireGuard 网段 |
| edge-nginx | 配置 HTTPS + 限流 + 安全头 + 按域名公开/IP 白名单；nonprod/prod 双实例各自独立证书 |
| WireGuard (`wg-easy`) & SSH 加密接入 | 由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 落实：SSH 一机一密 + 2GB Swap + 公网安全组仅开 1 个高位隐身 UDP 端口 + `TCP 80/443`；彻底封死公网 `22`/数据库/K3s；管理台 `:51821` 锁死 `127.0.0.1`；双域独立网段与跨界最小权限白名单 |

---

## 第五部分：严格部署与投产顺序

按照组件的底层依赖关系（网络 → 存储 → 资产 → 中间件 → 配置中心 → 计算底座 → 网关），严格遵循 **"先全局后局部，先测试后生产"** 的安全原则。

### 部署阶段总览

```
阶段一: 全局基建与资产核心 (内网全局区)
    │
    ▼
阶段二: 配置中心全量初始化 (Dev/SIT/FAT/UAT Apollo 一次到位，仅 Prod 留到阶段四)
    │
    ▼
阶段三: 非生产环境建设 (中间件 + 计算底座 + CI/CD)
    │   ├─ 各环境独立中间件 (MySQL/Redis/MongoDB/RabbitMQ/Consul，K3s 外部部署)
    │   ├─ 非生产 K3s 集群 (仅运行业务微服务)
    │   ├─ 非生产 LGT 观测栈 (K3s 外部部署)
    │   └─ 非生产 CI/CD (GitLab Runner)
    │
    ▼
阶段四: 生产防线建设 (Prod Zone，物理孤岛)
    │
    ▼
阶段五: 外网大门开启 (DMZ 放行 — 生产 edge-nginx)
    │
    ▼
    ✅ 全线贯通，正式对外服务
```

---

### 阶段一：全局基建与资产核心 (内网全局区)

> **目标**：建立企业内网的基础网络、研发资产管理平台。此阶段完成后，开发团队即可进行代码编写和本地开发。

#### 1.1 内部网络路由初始化

| **序号** | **部署内容** | **Skill** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|
| 1-1 | 部署 DNS 服务 | `setup-dns` | Docker 环境 | 建立内网统一域名解析，配置 `*.renew.com` 泛解析，规划好全部 hosts.lan 域名映射（包括后续所有服务的域名） |
| 1-2 | 部署内网反代入口 | `setup-infra-nginx` | 1-1 (DNS) | 部署内网统一流量总闸，**部署前预配置好所有反代规则和 IP 域名映射**（见下方预配置清单），包括尚未部署的服务（GitLab/Nexus/Harbor/Grafana/Apollo 等），后续服务部署到位后即自动生效 |

> **infra-nginx 预配置原则**：infra-nginx 在部署时就将**所有已知服务**的反代规则一次性配置完毕。Nginx 后端 upstream 不可达时仅返回 502，不影响自身运行。服务部署到位后域名即自动可用。

**infra-nginx 预配置规范**（部署前按规则一次性配置）：

| **类型** | **域名规范** | **示例** | **说明** |
|---------|------------|---------|------|
| HTTP 反代 — 全局唯一 | `{service}.renew.com` | `gitlab.renew.com` → GitLab 后端 | 仅测试机房一套：GitLab、Nexus、Harbor、DNS Web UI |
| HTTP 反代 — 非生产域级 UI | `{service}-nonprod-ui.renew.com` | `grafana-nonprod-ui.renew.com` → 非生产 Grafana | 非生产 LGT UI：Grafana、Prometheus UI、Alertmanager（生产 UI 不走 infra-nginx） |
| HTTP 反代 — 全局单门户 | `apollo.renew.com` | `apollo.renew.com` → Apollo Portal | 全局统一门户（跨生产 WireGuard 挂载 PRO） |
| HTTP 反代 — 非生产环境级 UI | `{service}-{env}-ui.renew.com` | `consul-dev-ui.renew.com` → Dev Consul UI | dev/sit/fat/uat 4 环境 Consul UI、RabbitMQ UI |
| HTTP 反代 — 非生产 Apollo Config | `apollo-config-{env}.renew.com` | `apollo-config-fat.renew.com` → FAT Config | dev/sit/fat/uat Config Service（生产直连 `:8605`，不走 infra-nginx） |
| HTTP 反代 — 非生产业务应用 | `*.{env}.web.renew.com` / `*.{env}.api.renew.com` | `*.fat.web.renew.com` → K3s nonprod Traefik | 非生产业务流量内网直达（生产业务走 `edge-nginx (prod)`） |
| TCP 透传 | 按端口转发 | `:2222` → GitLab SSH，`:8082` → Nexus Docker | TCP 流量直接透传 |

> **说明**：
>
> - 具体的后端端口由各 `setup-*` Skill 自行定义，此处仅规范域名命名规则和反代类型
> - **-ui 后缀普遍适用**（环境级 ④ 和域级共用 ②）：`consul-dev-ui.renew.com`（代理）vs `consul-dev.renew.com`（hosts.lan 直连）；`grafana-nonprod-ui.renew.com`（代理）无对应直连域名
> - 直连域名（otel/loki/tempo/prometheus 数据端口、环境级中间件）写入 hosts.lan；Web UI 域名由泛解析自动落入 infra-nginx

**验证检查点**：

- [ ] 所有服务器 `nslookup *.renew.com` 解析正常
- [ ] `curl http://gitlab.renew.com` 返回 502（GitLab 未部署时属正常，验证 nginx 反代已配置）

#### 1.2 研发资产仓库建设

| **序号** | **部署内容** | **Skill** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|
| 1-3 | 部署代码仓库 | `setup-gitlab` | 1-1 (DNS) | 拉起 GitLab，初始化组织架构和项目分组，激活企业版许可证 |
| 1-4 | 部署依赖包私服 | `setup-nexus` | 1-1 (DNS) | 拉起 Nexus，配置 Maven/NPM 代理缓存，添加阿里云等国内镜像源 |
| 1-5 | 部署镜像仓库 | `setup-harbor` | 1-1 (DNS) | 拉起 Harbor，为后续 K3s 拉取业务镜像做准备 |

> **并行说明**：1-3、1-4、1-5 无互相依赖，可**全部并行部署**。
>
> **无需再更新 infra-nginx**：由于 1-2 已预配置好所有反代规则，服务部署到位后域名即自动可用，无需额外操作。

**验证检查点**：

- [ ] `http://gitlab.renew.com` 可登录（infra-nginx 反代自动生效）
- [ ] `http://nexus.renew.com` Maven 代理可用
- [ ] `http://harbor.renew.com` 镜像仓库可访问
- [ ] Docker 配置 `insecure-registries: ["harbor.renew.com"]`

---

### 阶段二：配置中心全量初始化 (非生产 Apollo 一次到位)

> **目标**：一次性搭建完整的非生产配置管理平台。部署完成后，即可登录 Portal 查看和管理 Dev/SIT/FAT/UAT 四个环境的配置。**仅 Prod 生产环境在阶段四单独搭建**。
>
> **合并部署策略**：Apollo 专用 MySQL、Portal、四环境 Config/Admin 由 `setup-apollo --env nonprod` 一个命令一次性拉起，不拆分为"MySQL 先部署、应用后部署"两步，降低依赖协调和时序风险。

| **序号** | **部署内容** | **Skill / 操作** | **前置依赖** | **核心动作** |
|---------|-------------|-----------------|-------------|-------------|
| 2-1 | 一次到位部署非生产 Apollo 全套（MySQL + Portal + 4 环境 Config/Admin） | `setup-apollo --env nonprod` | 1-1 (DNS) | 通过一个 Docker Compose 编排一次性拉起 **10 个容器**：<br>① Apollo 专用 MySQL（初始化 5 个 Schema：`ApolloPortalDB`、`ApolloConfigDB_dev/sit/fat/uat`）<br>② Apollo Portal (:8070)<br>③ Dev/SIT/FAT/UAT Config (:8601-8604)<br>④ Dev/SIT/FAT/UAT Admin (:8611-8614)<br>Portal 中自动配置各环境 Meta Server 地址，使四个环境即刻可用 |

**Apollo 非生产部署详情**：

| **环境** | **Config Service** | **Admin Service** | **数据库 Schema** | **Meta Server 地址** |
|---------|-------------------|-------------------|-------------------|---------------------|
| DEV | `:8601` | `:8611` | `ApolloConfigDB_dev` | `http://apollo-config-dev:8080` |
| SIT | `:8602` | `:8612` | `ApolloConfigDB_sit` | `http://apollo-config-sit:8080` |
| FAT | `:8603` | `:8613` | `ApolloConfigDB_fat` | `http://apollo-config-fat:8080` |
| UAT | `:8604` | `:8614` | `ApolloConfigDB_uat` | `http://apollo-config-uat:8080` |
| Portal | `:8070` | — | `ApolloPortalDB` | — |

> **说明**：`apollo.portal.envs = dev,sit,fat,uat,pro`，其中 PRO 环境此时配置为空占位，在阶段四生产搭建时才接入真实的生产 Config Service。

**验证检查点**：

- [ ] Apollo 专用 MySQL 可连接，5 个数据库（1 Portal + 4 Config）全部已创建
- [ ] `http://apollo.renew.com` Portal 可登录（默认 apollo/admin）
- [ ] Portal 环境列表显示 DEV/SIT/FAT/UAT 四个环境状态均为 **可用**
- [ ] PRO 环境状态为不可用（正常，等阶段四接入）
- [ ] `curl http://apollo-config-dev.renew.com/health` 返回正常
- [ ] `curl http://apollo-config-sit.renew.com/health` 返回正常
- [ ] `curl http://apollo-config-fat.renew.com/health` 返回正常
- [ ] `curl http://apollo-config-uat.renew.com/health` 返回正常

---

### 阶段三：非生产环境建设 (中间件 + 计算底座 + CI/CD)

> **目标**：搭建供研发和测试团队使用的内部环境，并打通自动化部署流水线。
>
> **关键说明**：
>
> - 所有中间件（MySQL/Redis/MongoDB/RabbitMQ/Consul）均在 K3s **外部**以独立 Docker Compose 部署，与 K3s 无关
> - K3s 仅作为纯粹的业务应用运行底座，只负责微服务代码的编排和调度
> - Apollo Config/Admin Service 已在阶段二一次性部署完毕，本阶段无需处理

#### 3.1 Dev 环境中间件部署 (基准环境)

> 所有中间件部署在 K3s 外部的独立物理机/虚拟机上，通过 DNS 域名供 K3s 内的业务 Pod 直连。

| **序号** | **部署内容** | **Skill** | **部署方式** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|-------------|
| 3-1 | 部署 Dev 业务 MySQL | `setup-mysql` | K3s 外部独立 Docker Compose | 1-1 (DNS) | 独立物理机/虚拟机部署，域名: `mysql-dev.renew.com` |
| 3-2 | 部署 Dev Redis | `setup-redis` | K3s 外部独立 Docker Compose | 1-1 (DNS) | 独立部署，域名: `redis-dev.renew.com` |
| 3-3 | 部署 Dev MongoDB | `setup-mongodb` | K3s 外部独立 Docker Compose | 1-1 (DNS) | 独立部署，域名: `mongodb-dev.renew.com` |
| 3-4 | 部署 Dev RabbitMQ | `setup-rabbitmq` | K3s 外部独立 Docker Compose | 1-1 (DNS) | 独立部署，域名: `rabbitmq-dev.renew.com` |
| 3-5 | 部署 Dev Consul | `setup-consul` | K3s 外部独立 Docker Compose | 1-1 (DNS) | 独立部署，域名: `consul-dev.renew.com` |

> **并行说明**：3-1 ~ 3-5 无互相依赖，可**全部并行部署**。

**验证检查点**：

- [ ] Dev MySQL 可连接: `mysql -h mysql-dev.renew.com -P 3306`
- [ ] Dev Redis 可连接: `redis-cli -h redis-dev.renew.com ping`
- [ ] Dev MongoDB 可连接: `mongosh mongodb-dev.renew.com:27017`
- [ ] Dev RabbitMQ 管理 UI 可访问: `rabbitmq-dev.renew.com:15672`
- [ ] Dev Consul UI 可访问: `consul-dev.renew.com:8500`

#### 3.2 横向扩展测试环境中间件 (SIT/FAT/UAT)

**复制 Dev 模式**，为 SIT、FAT、UAT 各部署一套**完全独立的**中间件（均在 K3s 外部独立部署）：

| **操作** | **SIT** | **FAT** | **UAT** |
|---------|---------|---------|---------|
| MySQL (独立 Docker Compose) | `mysql-sit.renew.com` | `mysql-fat.renew.com` | `mysql-uat.renew.com` |
| Redis (独立 Docker Compose) | `redis-sit.renew.com` | `redis-fat.renew.com` | `redis-uat.renew.com` |
| MongoDB (独立 Docker Compose) | `mongodb-sit.renew.com` | `mongodb-fat.renew.com` | `mongodb-uat.renew.com` |
| RabbitMQ (独立 Docker Compose) | `rabbitmq-sit.renew.com` | `rabbitmq-fat.renew.com` | `rabbitmq-uat.renew.com` |
| Consul (独立 Docker Compose) | `consul-sit.renew.com` | `consul-fat.renew.com` | `consul-uat.renew.com` |

> **效率建议**：各环境的中间件部署可并行执行（部署在不同物理机/虚拟机上）。
>
> **Apollo 无需操作**：各环境的 Apollo Config/Admin Service 已在阶段二一次性部署完毕，无需在此阶段重复处理。

#### 3.3 非生产计算底座与观测平台

| **序号** | **部署内容** | **Skill** | **部署方式** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|-------------|
| 3-6 | 部署非生产 K3s 集群 | `setup-k3s` | 独立物理机/虚拟机 | 1-1 (DNS) | 建立非生产 K3s 集群（仅运行业务微服务），创建 Namespace: `dev`, `sit`, `fat`, `uat`；配置 CoreDNS 转发 `.renew.com` 到 dnsmasq，使 Pod 可通过 DNS 直连外部中间件 |
| 3-7 | 部署非生产 LGT 栈 | `setup-tempo` + `setup-loki` + `setup-prometheus` + `setup-grafana` + `setup-otel-collector` | K3s **外部**独立服务器 (Docker Compose) | 1-1 (DNS) | 在 K3s 外部独立服务器拉起完整可观测性栈；env 标签由 app.sh 通过 `OTEL_RESOURCE_ATTRIBUTES` 环境变量注入（详见 `observability-env-isolation.md`） |

> **并行说明**：3-6 和 3-7 无直接依赖，可并行部署。但 LGT 栈内部需按依赖顺序：Tempo/Loki → Prometheus → Grafana + OTel Collector。

#### 3.4 非生产 CI/CD 闭环

| **序号** | **部署内容** | **Skill** | **部署方式** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|-------------|
| 3-8 | 一站式部署非生产 CI/CD 执行环境 | `setup-gitlab-runner` | K3s **外部**独立节点 (Docker Compose) | 1-3 (GitLab), 1-5 (Harbor), 3-6 (K3s) | 一次性完成：静态工具下载 → app.sh/settings.xml 上传 → kubeconfig 配置 → 基础镜像推送 → Runner 容器启动；注册后打上 `tag: non-prod` |
| 3-9 | 导入 Apollo 配置模板 | `setup-cicd` | — | 2-1 (Apollo) | 将 `apollo-tech-common.properties` 导入 Apollo `tech.common` namespace（首次部署必做） |
| 3-10 | Demo 端到端验证 | `setup-cicd demo` | — | 3-8, 3-9 | 推送 Demo 项目验证完整 Pipeline 链路 |
| 3-11 | 编写 CI/CD Pipeline | `.gitlab-ci.yml` | — | 3-8 | 配置开发分支提交后的自动化流水线：编译 → 打包镜像 → 推至 Harbor → 部署至对应 K3s Namespace |

**Pipeline 验证**：

- [ ] 开发分支提交触发 CI/CD，`non-prod` Runner 接管
- [ ] 镜像成功推送至 Harbor
- [ ] 微服务 Pod 在 `dev` Namespace 正常运行
- [ ] Pod 通过 DNS 直连 K3s 外部的 Dev 环境独立中间件（MySQL/Redis/Consul 等）
- [ ] Pod 通过 `apollo-config-dev.renew.com` 成功拉取 Apollo 配置

#### 3.5 非生产公网入口（可选）

> **目标**：为非生产环境提供公网访问入口，方便外部测试人员访问。

| **序号** | **部署内容** | **Skill** | **部署位置** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|
| 3-12 | 部署非生产边缘网关 | `setup-edge-nginx --env nonprod` | 非生产域 DMZ 节点 (独立公网 IP) | 处理 dev/sit/fat/uat 公网流量，按域名配置公开/IP 白名单 |
| 3-13 | 部署非生产 WireGuard VPN | 外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | 测试机房边缘节点 | 为研发/测试提供机房内网接入（`10.21.0.0/24`），自动推送 `dnsmasq` 解析 `*.renew.com` |

---

### 阶段四：生产防线建设 (Prod Zone)

> **目标**：打造与测试环境完全物理隔离的"生产孤岛"，应对金融级安全合规审查。

#### 4.1 生产独立中间件建设

> 初期与测试环境保持一致，采用单实例 Docker Compose 部署。后续可按需升级为高可用架构（见第一部分 4.2 备注）。

| **序号** | **部署内容** | **Skill** | **部署方式** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|
| 4-1 | 部署生产 MySQL | `setup-mysql` | K3s 外部独立 Docker Compose | 生产专属独立实例，域名: `mysql-prod.renew.com` |
| 4-2 | 部署生产 Redis | `setup-redis` | K3s 外部独立 Docker Compose | 生产专属独立实例，域名: `redis-prod.renew.com` |
| 4-3 | 部署生产 MongoDB | `setup-mongodb` | K3s 外部独立 Docker Compose | 生产专属独立实例，域名: `mongodb-prod.renew.com` |
| 4-4 | 部署生产 RabbitMQ | `setup-rabbitmq` | K3s 外部独立 Docker Compose | 生产专属独立实例，域名: `rabbitmq-prod.renew.com` |
| 4-5 | 部署生产 Consul | `setup-consul` | K3s 外部独立 Docker Compose | 生产专属独立实例，域名: `consul-prod.renew.com` |

> **并行说明**：4-1 ~ 4-5 无互相依赖，可全部并行部署。

**验证检查点**：

- [ ] 生产中间件全部独立运行，域名解析正确

#### 4.2 生产配置中心接入

> **合并部署策略**：生产 Apollo 专用 MySQL + Config + Admin 由 `setup-apollo --env prod` 一个命令一次性拉起，与非生产阶段二合并部署策略一致。

| **序号** | **部署内容** | **Skill / 操作** | **核心动作** |
|---------|-------------|-----------------|-------------|
| 4-6 | 一次到位部署生产 Apollo 全套（MySQL + Config + Admin） | `setup-apollo --env prod` | 通过一个 Docker Compose 编排在生产网段一次性拉起 **3 个容器**：<br>① 生产 Apollo 专用 MySQL（初始化 `ApolloConfigDB_prod`）<br>② 生产 Config Service (:8605)<br>③ 生产 Admin Service (:8615)<br>与非生产 Apollo MySQL 完全物理隔离 |
| 4-7 | Portal 跨生产 WireGuard 挂载 PRO | Portal 配置 | 在 Apollo Portal 宿主机配置生产 WireGuard 客户端（固定 IP `10.31.0.6`，生产侧仅放行 `:8605/:8615`），Portal `PRO` Meta Server 指向 `http://apollo-config-prod.renew.com:8605`，实现单门户统一管控且后端数据物理隔离 |

**验证检查点**：

- [ ] Apollo Portal 中 PRO 环境状态变为可用
- [ ] 生产 Config Service 健康检查通过（生产 VPC 内与 Portal 宿主机 `curl http://apollo-config-prod.renew.com:8605/health` 均返回 UP）

#### 4.3 生产独立底座与 WireGuard 接入建设

| **序号** | **部署内容** | **Skill** | **核心动作** |
|---------|-------------|-----------|-------------|
| 4-8 | 部署生产 K3s 集群 | `setup-k3s --env prod` | 在隔离生产 VPC 内拉起生产 K3s 集群，配置 CoreDNS 转发 `.renew.com` 到阿里云 PrivateZone（`100.100.2.136`），容器镜像指向阿里云 ACR |
| 4-9 | 部署生产 LGT 栈 | `setup-tempo --env prod` + `setup-loki --env prod` + `setup-prometheus --env prod` + `setup-grafana --env prod` + `setup-otel-collector --env prod` | 在生产 VPC 独立服务器拉起生产专用监控系统；PrivateZone 登记直连域名，运维经生产 WireGuard 带端口访问 |
| 4-10 | 部署生产 WireGuard VPN 与 SSH 加固 | 外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | 在生产 VPC 边缘拉起 `wg-easy:14`（隐身 UDP 入口，`10.31.0.0/24`），推送 PrivateZone DNS `100.100.2.136`，配置跨界最小权限白名单、2GB Swap 与失联应急方案；验证通过后封死全 VPC 公网 `22` 端口 |

> **并行说明**：4-8、4-9、4-10 无直接依赖，可并行部署。

#### 4.4 生产构建节点部署

| **序号** | **部署内容** | **Skill** | **前置依赖** | **核心动作** |
|---------|-------------|-----------|-------------|-------------|
| 4-11 | 一站式部署生产 CI/CD 执行环境 | `setup-gitlab-runner --env prod` | 1-3 (GitLab), 1-4 (Nexus), 4-8 (生产 K3s), 4-10 (生产 WireGuard) | 部署在测试机房独立节点（本地高速拉取 GitLab 与 Nexus），常驻连接生产 WireGuard（固定 IP `10.31.0.5`，忽略 DNS 推送，生产侧白名单**仅放行 `:6443` 与 `:8605`**）；镜像推送至阿里云 ACR，打上 `tag: prod` |

---

### 阶段五：外网大门开启 (DMZ 放行)

> **目标**：将网络入口打通，迎接真实用户流量。这是整个部署的**最后一步**。

#### 5.1 网关路由配置

| **序号** | **部署内容** | **Skill** | **核心动作** |
|---------|-------------|-----------|-------------|
| 5-1 | 部署生产边缘网关 | `setup-edge-nginx --env prod` | 在生产专属的公网 DMZ 服务器（独立公网 IP、独立机房）上拉起生产 edge-nginx，配置 SSL 证书和路由规则 |
| 5-2 | 配置公网 DNS 解析 | 公网 DNS 服务商 | 将生产域名（如 `*.prod.web/api.renew.com`）解析到生产专属的 edge-nginx 公网 IP |
| 5-3 | 添加白名单路由（可选） | `setup-edge-nginx add-route` | 为管理后台等受限域名配置 IP 白名单 |

#### 5.2 生产自动化发版流程启动

```
开发侧触发 master 分支合并或打上 Release Tag (如 v1.0.0)
    │
    ▼
GitLab CI/CD 触发 Pipeline
    │
    ▼
tag: prod 的 Runner 接管
    │
    ├─ 编译构建 (Maven/Gradle)
    ├─ 打包镜像 → 推送 Harbor
    ├─ 拉取生产 Apollo 配置
    └─ kubectl apply → 生产 K3s 集群
    │
    ▼
业务 Pod 滚动更新
    │
    ▼
K3s Traefik Ingress 路由生效 → edge-nginx 透传 → 用户可访问
    │
    ▼
✅ 生产环境全线贯通，正式对外服务
```

**上线验证清单**：

- [ ] edge-nginx HTTPS 证书有效，域名解析正确
- [ ] 生产 K3s Pod 全部 Running，健康检查通过
- [ ] 业务 API 端到端测试通过
- [ ] 生产 Grafana 监控看板数据正常
- [ ] 告警规则已配置并生效（Alertmanager → 钉钉/邮件）

---

## 附录 A：技术栈版本清单

| **分层** | **服务** | **版本** | **端口** | **用途** |
|---------|---------|---------|---------|---------|
| DNS | dnsmasq | latest | 53 / 5380 | 局域网域名解析 |
| 内部入口 | infra-nginx | 1.27 | 80 / 2222 / 8082 | 内部 Web UI 统一入口 |
| 接入层 | edge-nginx | 1.27 | 80 / 443 | 公网边缘网关（DMZ） |
| 接入层（外部公共技能） | SSH + WireGuard (`wg-easy`) | v14 | 高位 UDP（默认 51820）/ 127.0.0.1:51821 | 由 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担内网安全接入隧道（测试/生产双实例隔离） |
| 数据存储 | MySQL | 8.4 LTS | 3306 | 业务主数据库 |
| 数据存储 | Redis | 8.0 | 6379 | 缓存 / 分布式锁 / 会话 |
| 数据存储 | MongoDB | 8.0 | 27017 | 文档数据库 |
| 消息中间件 | RabbitMQ | 4.0 | 5672 / 15672 / 15692 | 异步消息 / Quorum Queue |
| 服务治理 | Consul | 1.20 | 8500 / 8600 | 服务注册与发现 |
| 服务治理 | Apollo | 2.5.0 | 8070 / 8601-8605 / 8611-8615 | 分布式配置中心 |
| 可观测性 | OTel Collector | 0.120.0 | 4317 / 4318 / 8888 | 统一遥测数据网关 |
| 可观测性 | Tempo | 2.7.0 | 3200 | 分布式链路追踪 |
| 可观测性 | Loki | 3.5.0 | 3100 | 日志聚合 |
| 可观测性 | Prometheus + Alertmanager | v3.2 / v0.28 | 9090 / 9093 | 指标采集 + 告警 |
| 可观测性 | Grafana | 11.4 | 3000 | 统一可视化看板 |
| 研发支撑 | GitLab EE | 17.8 | 8929 / 8443 / 2222 | 代码托管 + CI/CD |
| 研发支撑 | GitLab Runner | 17.8 | — | CI/CD 执行器 |
| 研发支撑 | Nexus OSS | 3.87 | 8081 / 8082 | Maven/NPM 私服 |
| 研发支撑 | Harbor | 2.12 | 8880 | Docker 镜像仓库 |
| 业务应用 | K3s (含内置 Traefik Ingress) | v1.32 | 6443 / 8083 | 业务应用编排平台，8083 为 K3s 内置 Traefik Ingress 端口 |

### 业务框架版本对应

| **业务框架** | **版本** | **对应基础设施** |
|-------------|---------|----------------|
| JDK | 21（主力）/ 11（兜底） | JDK 21 用于 Spring Boot 3.x 方案 A；JDK 11 用于 Spring Boot 2.x 方案 B |
| Spring Boot | 3.5.x（主力）/ 2.7.x（兜底） | 3.x 采用 Micrometer + Bridge；2.x 采用 Java Agent |
| Spring Cloud | 2025.0.0 (Northfields) | Consul 1.20 |
| Apollo Client | 2.4.0 | Apollo 2.5.0 |
| Redisson | 4.3.0 | Redis 8.0 |
| Spring AMQP | 4.x | RabbitMQ 4.0 |
| **Micrometer Tracing** | 1.4.x | 方案 A 链路桥接，Spring Boot 3.x 内置 |
| **Micrometer Prometheus** | — | 方案 A/B 共用，产出 `/actuator/prometheus` 端点 |
| **OTel SDK (Bridge)** | 1.45+ | 方案 A 使用，配合 Micrometer Tracing 导出 OTLP |
| **OTel Java Agent** | 2.11.x | 方案 B 使用，JDK 8+ 兼容，SB 2.x 兜底 |
| OTel Collector | 0.120.0 | 统一 OTLP 接收网关 |
| Tempo | 2.7.0 | 链路后端 |
| Loki | 3.5.0 | 日志后端 |
| Prometheus | 3.2 | 指标拉取 + 告警 |
| Grafana | 11.4 | 统一看板 |

---

## 附录 B：setup-* Skill 与组件映射表

### B.1 部署次数与 `--env` 参数约定

| **Skill** | **服务** | **全局区** | **非生产×4** | **生产** | **部署次数** | **`--env` 取值** |
|-----------|---------|-----------|------------|---------|------------|----------------|
| `setup-dns` | dnsmasq | ✅ (1套) | — | — | 1 | 不接受 |
| `setup-infra-nginx` | infra-nginx | ✅ (1套) | — | — | 1 | 不接受 |
| `setup-gitlab` | GitLab EE | ✅ (1套) | — | — | 1 | 不接受 |
| `setup-nexus` | Nexus | ✅ (1套) | — | — | 1 | 不接受 |
| `setup-harbor` | Harbor | ✅ (1套) | — | — | 1 | 不接受 |
| `setup-apollo` | Apollo 全套（MySQL+Portal+Config+Admin） | — | ✅ (nonprod ×1 含 10 容器) | ✅ (prod ×1 含 3 容器) | 2 | `nonprod\|prod` |
| `setup-mysql` | 业务 MySQL | — | ✅ (4套) | ✅ (1套) | 5 | `dev\|sit\|fat\|uat\|prod` |
| `setup-redis` | Redis | — | ✅ (4套) | ✅ (1套) | 5 | `dev\|sit\|fat\|uat\|prod` |
| `setup-mongodb` | MongoDB | — | ✅ (4套) | ✅ (1套) | 5 | `dev\|sit\|fat\|uat\|prod` |
| `setup-rabbitmq` | RabbitMQ | — | ✅ (4套) | ✅ (1套) | 5 | `dev\|sit\|fat\|uat\|prod` |
| `setup-consul` | Consul | — | ✅ (4套) | ✅ (1套) | 5 | `dev\|sit\|fat\|uat\|prod` |
| `setup-k3s` | K3s | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-loki` | Loki | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-prometheus` | Prometheus | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-tempo` | Tempo | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-otel-collector` | OTel Collector | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-grafana` | Grafana | — | ✅ (1套共用) | ✅ (1套) | 2 | `nonprod\|prod` |
| `setup-gitlab-runner` | Runner + CI Job 执行环境 | — | ✅ (non-prod ×1) | ✅ (prod ×1) | 2 | `nonprod\|prod` |
| `setup-edge-nginx` | edge-nginx | — | ✅ (非生产公网 ×1) | ✅ (生产公网 ×1) | 2 | `nonprod\|prod` |
| `setup-cicd` | 业务接入指导（demo/integrate） | — | — | — | 0（仅引用） | 不接受（demo/integrate） |

> **总计**：本仓库整套完整部署涉及约 **42 次** `setup-*` Skill 调用；双域 SSH 加密接入与 WireGuard VPN 由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 独立承担（测试域 + 生产域各 1 次）。

### B.2 `--env` 参数标准契约

| **类型** | **适用 Skill** | **取值** | **默认值** | **传错处理** |
|---------|---------------|---------|-----------|-------------|
| A. 环境级完全独立 | `setup-mysql` / `setup-redis` / `setup-mongodb` / `setup-rabbitmq` / `setup-consul` | `dev\|sit\|fat\|uat\|prod` | `dev` | 报错退出 |
| B. 域级共用+生产独立 | `setup-k3s` / `setup-loki` / `setup-prometheus` / `setup-tempo` / `setup-otel-collector` / `setup-grafana` / `setup-gitlab-runner` / `setup-edge-nginx` | `nonprod\|prod` | `nonprod` | 报错退出 |
| C. 全局唯一 | `setup-dns` / `setup-infra-nginx` / `setup-gitlab` / `setup-nexus` / `setup-harbor` | 不接受 | — | 传入即报错 |
| D. Apollo 特殊合并 | `setup-apollo` | `nonprod\|prod`（nonprod 内含 4 子环境） | `nonprod` | 报错退出 |
| E. 业务接入指导 | `setup-cicd` | 不接受（action 为 `demo\|integrate`，非 `--env` 参数） | — | — |

---

## 版本历史

| **版本** | **日期** | **变更** |
|---------|---------|---------|
| 2.0.0 | 2026-12-14 | 落地「方案 B + 双 WireGuard VPN + 生产阿里云 VPC 自治孤岛」：(1) 测试机房 `infra-nginx` 彻底退出生产域，不再反代任何生产 UI/业务；生产全部 13 条内网域名由阿里云 PrivateZone 管理，运维连生产 WireGuard 后通过 `域名:端口` 直连管理 UI；(2) 双域 SSH 加密接入与 WireGuard VPN（基于 `wg-easy:14`）统一由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担，全面替代 OpenVPN，规划 `10.20~10.23`（测试）与 `10.30~10.33`（生产）互不重叠网段；(3) 明确唯二受控单向跨界节点：`gitlab-runner (prod)`（机房部署，仅放行 `:6443` + `:8605`，推阿里云 ACR）与全局单门户 `Apollo Portal`（仅放行 `:8605` + `:8615`），生产业务 Pod 经 PrivateZone 直连 `apollo-config-prod.renew.com:8605`，对测试机房零反向依赖 |
| 1.9.0 | 2026-04-27 | ② 域级直连数据端口扩展 alertmanager：将 `alertmanager-{nonprod\|prod}.renew.com:9093` 纳入 hosts.lan 必备清单（5 服务 × 2 域 = 10 条 → 6 服务 × 2 域 = 12 条；hosts.lan 总条数 35 → 37）。原因：Prometheus alerting 与 Loki ruler 需通过域名跨节点推送告警到 Alertmanager，原 ② 域级直连仅含 otel/loki/tempo/prometheus/k3s 时该域名无解析路径 |
| 1.8.0 | 2026-04-23 | 拆分第二部分 LGT 栈 env 标签隔离方案为独立文档 `observability-env-isolation.md`，蓝图章节重新编号（第二~六部分 → 第二~五部分） |
| 1.7.0 | 2026-04-21 | 优化 OTel Agent 部署方式（6.3.1 节）：(1) Agent 由 `setup-gitlab-runner` 统一管理，存放在宿主机 `/opt/tech-stack/cicd/` 并通过 volumes 挂载到容器；(2) 不再要求基础镜像预置 Agent；(3) 优势：跨 JDK 8~21 版本通用、更新只需替换文件、无需维护多个基础镜像 |
| 1.6.0 | 2026-04-21 | 第二部分重构为双方案并存结构：(1) 新增方案 A「Micrometer Observation + OTel Bridge」作为 Spring Boot 3.x 主力方案；(2) 原 Java Agent 降级为方案 B，仅用于 Spring Boot 2.x 兜底；(3) 明确 Metrics 走 Prometheus 拉取、Traces/Logs 走 OTLP 推送的通路解耦设计；(4) 补充 Micrometer Tracing / OTel Agent 版本到附录 A；(5) 新增 `ops.otelMode` 配置项；(6) 补充 Prometheus consul_sd 的 `metrics` 标签前提条件和基础设施抓取目标清单；(7) 补充方案 A/B 的 application.yml 完整示例（含 Consul 注册配置） |
| 1.5.0 | 2026-04-21 | 重构第二部分 LGT 栈 env 标签隔离方案：(1) 移除 DaemonSet Agent 和 kubernetes_sd_configs；(2) 统一使用 SDK 环境变量注入 `OTEL_RESOURCE_ATTRIBUTES`；(3) 增加 Spring Boot 接入指南和 `ops.supportOtel` 条件启用说明 |
| 1.4.0 | 2026-04-18 | 修正 Apollo nonprod 容器数量（11→10），实际为 MySQL×1 + Portal×1 + Config×4 + Admin×4 = 10 容器 |
| 1.3.1 | 2026-04-17 | 移除 `nginx.renew.com` 域名（infra-nginx 无管理 UI，无需专属域名） |
| 1.3.0 | 2026-04-17 | 职责重组：(1) `setup-gitlab-runner` 吸收 CI Job 执行环境准备（app.sh、kubeconfig、静态工具、基础镜像），一站式部署；(2) `setup-cicd` 职责收缩为业务接入指导（demo/integrate）；(3) 更新阶段三 CI/CD 部署步骤，移除冗余的 Harbor Secret 创建（由 app.sh 自动处理） |
| 1.2.0 | 2026-04-17 | 两项关键优化：(1) Apollo 合并部署 —— Apollo MySQL 由 `setup-apollo` 内置管理，`--env nonprod` 一次拉起 10 容器，`--env prod` 一次拉起 3 容器，setup-mysql 退回仅 5 次业务部署；(2) 附录 B 新增 `--env` 参数标准契约（6 类分类表），明确每个 skill 的多环境部署参数 |
| 1.1.0 | 2026-04-16 | 三项核心优化：(1) infra-nginx 改为部署前预配置全部反代规则；(2) Apollo 阶段二一次性完成四个非生产环境全部初始化；(3) 明确所有中间件在 K3s 外部独立 Docker Compose 部署 |
| 1.0.0 | 2026-04-16 | 初始版本：基于参考文档与正式文档整合优化，输出完整架构蓝图 |
