# 上云参考架构（生产域自治化方案）

> **文档定位**：本文档是 `architecture-blueprint.md`（v2.0.0）的生产域自治化落地规范。**无论测试域与生产域各自采用自建机房还是公有云，都必须严格遵循同一套双域物理孤岛布局**——上云场景以阿里云 PrivateZone + ACR 落地生产对标底座，纯自建生产机房场景以独立生产 DNS + 独立生产 Harbor 落地，隔离边界、双 WireGuard 与零反向依赖原则完全一致。
>
> **核心目标**：让生产域成为真正的"物理孤岛"——在测试机房整体崩溃、断电、断网的情况下，生产环境仍能独立运行、自我重启与扩缩容、并通过生产 WireGuard VPN 独立运维管控（仅接受故障期内暂停发版与配置变更）。
>
> **不变的边界**：内部统一域名后缀仍为 `*.renew.com`；外部公网业务域名由部署方自定义。

> **方案 B 核心约束**：生产 VPC 内不部署 `prod-infra-nginx`，测试机房 `infra-nginx` 也**彻底退出生产域**（不跨网段反代任何生产 UI 或生产业务）。生产全部 13 条内网域名由 **阿里云 PrivateZone** 管理；运维连入 **生产 WireGuard VPN（由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 部署）** 后，通过 `域名:端口` 直连生产运维界面（如 `grafana-prod.renew.com:3000`、`rabbitmq-prod.renew.com:15672`、`consul-prod.renew.com:8500`）与 `kubectl`。

---

## 目录

- [一、适用场景与故障容忍边界](#一适用场景与故障容忍边界)
- [二、生产自治化：消除所有反向跨域依赖](#二生产自治化消除所有反向跨域依赖)
- [三、目标网络拓扑与双 WireGuard 隔离](#三目标网络拓扑与双-wireguard-隔离)
- [四、分优先级改造清单](#四分优先级改造清单)
- [五、域名设计方案](#五域名设计方案)
- [六、关键风险与缓解措施](#六关键风险与缓解措施)
- [七、灾备演练 SOP](#七灾备演练-sop)
- [八、部署方确认清单](#八部署方确认清单)
- [附录 A：测试机房 vs 阿里云生产对照表](#附录-a测试机房-vs-阿里云生产对照表)
- [附录 B：生产增量落地清单](#附录-b生产增量落地清单)

---

## 一、适用场景与故障容忍边界

### 适用场景

1. 测试环境与研发资产（GitLab / Nexus / Harbor / Apollo Portal）部署在自建机房，生产环境部署在阿里云生产 VPC
2. 金融/合规要求生产与非生产物理隔离、最小权限分权（普通研发不可接触生产内网）
3. 业务对 RTO / RPO 有明确目标，要求测试机房故障零传导至生产

### 故障场景定义

以"**测试机房整体崩溃 / 断网**"为最坏假设，要求生产域在该状态下：

- ✅ 已运行的生产服务正常对外
- ✅ 生产 K3s 节点重启 / Pod 被驱逐重调度 / HPA 扩容均可独立拉取 ACR 镜像并拉取本地 Apollo Config 恢复
- ✅ 运维通过 **生产 WireGuard VPN** 独立接入生产 VPC，正常使用 `kubectl` 与访问生产 Grafana / Prometheus / RabbitMQ / Consul（不依赖测试机房）
- ✅ 告警通道独立走公网 Webhook（钉钉/飞书）+ 公网 SMTP
- ⚠️ 接受：测试机房故障期内暂停发版与 Apollo Portal 配置变更（已运行与新启动 Pod 均由生产 VPC 内 `apollo-config-prod:8605` 及本地缓存兜底）

---

## 二、生产自治化：消除所有反向跨域依赖

**架构铁律：生产 VPC 对测试机房零反向依赖。** 以下四项生产运行时闭环依赖必须全部本地化于生产 VPC / 阿里云内：

| # | 依赖项 | 本地化方案 | 消除的致命风险 |
|---|---|---|---|
| 1 | 生产内部 DNS | **阿里云 PrivateZone** 绑定生产 VPC | 消除对测试机房 `dnsmasq` 依赖，Pod 与运维全在 VPC 内解析 `*.renew.com` |
| 2 | 生产容器镜像 | **阿里云 ACR 企业版**（开启跨地域复制） | 消除对测试机房 Harbor 依赖，K3s 节点重启与 HPA 扩容永不拉镜像失败 |
| 3 | 生产配置拉取 | 生产 VPC 内 `apollo-config-prod:8605`（PrivateZone 直连） | 消除对测试机房 `infra-nginx` 反代依赖，新 Pod 启动随时拉到配置 |
| 4 | 运维接入与告警 | **生产 WireGuard VPN** + 公网钉钉/SMTP 告警 | 测试机房断网时，运维仍可独立接入生产排障并收到告警 |

### 唯二受控单向跨界节点（测试机房 → 生产 VPC）

| 测试机房跨界节点 | 固定生产 WG IP | 生产侧防火墙白名单（最小权限） | 职责 |
|---|---|---|---|
| **`gitlab-runner (prod)`** | `10.31.0.5` | 仅放行生产 `k3s-prod:6443` + `apollo-config-prod:8605` | 在机房本地高速拉取 GitLab 代码与 Nexus 依赖，构建镜像直推阿里云 ACR，再经生产 WireGuard 执行 `kubectl apply` |
| **全局 `Apollo Portal`** | `10.31.0.6` | 仅放行生产 `apollo-config-prod:8605` + `apollo-admin-prod:8615` | 保持单门户统一管理 `DEV/SIT/FAT/UAT/PRO`（靠 Portal 严格 RBAC 控 PRO 变更权限） |

> 其余测试机房所有节点（包括 `infra-nginx`、所有测试中间件与测试 K3s）**均不连接生产 WireGuard**，物理隔离。

---

## 三、目标网络拓扑与双 WireGuard 隔离

```
┌────────────────────────────────────────────────────────────────────────┐
│                            公网业务入口层                               │
│  公网用户 / 渠道 ──► *.{prodPublicDomain}    ──► edge-nginx (prod) :443 │
│  外部联调 / 测试 ──► *.{nonprodPublicDomain} ──► edge-nginx (nonp) :443 │
└───────────────────────────────┬───────────────────────────────┬────────┘
                                ▼                               ▼
┌──────────────────────────────────────────┐  ┌──────────────────────────────────────────┐
│  阿里云生产 VPC（物理孤岛 10.30.0.0/16）  │  │  自建测试机房（10.20.0.0/16）              │
│                                          │  │                                          │
│  安全组入方向仅放行 3 端口：               │  │  全局共享层：                             │
│    • TCP 80 / 443（edge-nginx prod）     │  │    dnsmasq · infra-nginx (不含生产规则)  │
│    • UDP 51820/高位端口（生产 WireGuard） │  │    GitLab · Nexus · Harbor               │
│  彻底封死公网 22 / DB / K3s :6443        │  │    Apollo Portal（单门户，挂生产 WG）     │
│                                          │  │                                          │
│  生产闭环底座：                           │  │  非生产域 NonProd：                       │
│    PrivateZone · ACR · Apollo prod:8605  │  │    K3s (4 NS) · LGT 栈 · 4 套独立中间件   │
│                                          │  │    Runner nonprod                        │
│  生产运行层：                             │  │    Runner prod（机房部署，挂生产 WG）     │
│    K3s prod (10.32/10.33) · LGT prod     │  │                                          │
│    RDS / Redis / Mongo / RMQ / Consul    │  │  ▲ 测试 WireGuard (10.21.0.0/24)         │
│                                          │  │    普通研发/测试/运维接入（碰不到生产）    │
│  ▲ 生产 WireGuard (10.31.0.0/24)         │  └──────────────────┬───────────────────────┘
│    仅运维/发布管理员持证 + 2 台跨界机     │                     │ 仅 Runner prod (:6443/:8605)
└───────────────────▲──────────────────────┘                     │ & Apollo Portal (:8605/:8615)
                    └────────────────────────────────────────────┘ (单向 WireGuard 加密隧道)

   告警通道（独立于测试机房）：
   生产 Alertmanager ──► 公网 Webhook（钉钉 / 飞书） + 公网 SMTP（邮件）
```

### 全域私网 CIDR 规划（零冲突）

| 区域 | 业务/主机网段 | WireGuard 客户端池 | K3s Pod CIDR | K3s Service CIDR |
|---|---|---|---|---|
| **自建测试机房** | `10.20.0.0/16` | `10.21.0.0/24` | `10.22.0.0/16` | `10.23.0.0/16` |
| **阿里云生产 VPC** | `10.30.0.0/16` | `10.31.0.0/24` | `10.32.0.0/16` | `10.33.0.0/16` |

---

## 四、分优先级改造清单

### P0 — 生产上线必做

#### 4.1 DNS 层：阿里云 PrivateZone 接管（方案 B）

| 项 | 做法 |
|---|---|
| 部署 | 阿里云 PrivateZone，创建 `renew.com` 私有域并绑定生产 VPC |
| 域名清单（13 条，全部指生产 VPC 内网 IP） | `mysql-prod` / `redis-prod` / `mongodb-prod` / `rabbitmq-prod` / `consul-prod` / `otel-prod` / `loki-prod` / `tempo-prod` / `prometheus-prod` / `alertmanager-prod` / `grafana-prod` / `k3s-prod` / **`apollo-config-prod`** |
| K3s CoreDNS | `coredns-custom` 将 `.renew.com` forward 指向阿里云 VPC 内置 DNS（`100.100.2.136` / `100.100.2.138`） |
| 运维访问方式 | 连入生产 WireGuard VPN（自动推送生产 DNS `100.100.2.136`）后，直接通过 `域名:端口` 访问生产管理 UI |
| 验证 | 断开测试机房网络，在生产节点执行 `nslookup mysql-prod.renew.com` 与 `kubectl rollout restart` 均正常 |

**业务 Pod `apollo.meta` 端口约定**：

| 环境 | `apollo.meta`（`app.sh` 注入） | 路径 |
|---|---|---|
| `dev` / `sit` / `fat` / `uat` | `http://apollo-config-{env}.renew.com` | 测试机房 `infra-nginx` :80 → :8601-8604 |
| **`prod`** | **`http://apollo-config-prod.renew.com:8605`** | **生产 DNS（PrivateZone / 独立生产 DNS）直连 `:8605`（阿里云用 `app-aliyun-prod.sh`，同机房自建生产 `app.sh` 同样统一直连 `:8605`）** |

#### 4.2 镜像层：阿里云 ACR

| 项 | 做法 |
|---|---|
| 实例 | 阿里云 ACR 企业版（开启漏洞扫描 + 镜像签名 + 跨地域复制） |
| CI 触发 | `release/*` 分支合并或打 `v*` Tag → `tag: prod` Runner 接管 |
| 推送策略 | 生产发版直接构建并推阿里云 ACR（不复用测试机房 Harbor，避免 Harbor 故障传染） |
| 镜像一致性保障 | ① `pom.xml` / `package.json` 锁版本禁用 SNAPSHOT；② Dockerfile `FROM` 锁 digest；③ 生产 K3s 配置 `imagePullSecrets` 指向 ACR |

#### 4.3 反代与管理台访问（方案 B：彻底取消 `infra-nginx` 涉足生产）

- **测试机房 `infra-nginx`**：**移除全部 7 组生产反代配置**（`grafana-prod-ui` / `prometheus-prod-ui` / `alertmanager-prod-ui` / `consul-prod-ui` / `rabbitmq-prod-ui` / `apollo-config-prod` / `*.prod.{web|api}`），确保普通研发持有测试 WireGuard 时绝对无法触达任何生产管理端口（尤其是默认无认证的 Prometheus / Alertmanager）。
- **生产 VPC 内部不部署 `prod-infra-nginx`**。运维连入 **生产 WireGuard VPN** 后通过 PrivateZone 直接访问：
  - Grafana：`http://grafana-prod.renew.com:3000`
  - RabbitMQ Management：`http://rabbitmq-prod.renew.com:15672`
  - Consul UI：`http://consul-prod.renew.com:8500`
  - Prometheus / Alertmanager：`http://prometheus-prod.renew.com:9090` / `:9093`
  - MongoDB / MySQL / Redis：客户端直连 `mongodb-prod.renew.com:27017` / `mysql-prod.renew.com:3306` / `redis-prod.renew.com:6379`
- **公网入口 `edge-nginx (prod)`**：阿里云安全组放行 `TCP 80/443`，在 `edge-nginx` 内按域名区分 3 类策略——① 公开业务域名；② 上下游渠道专用域名（`--mode whitelist` 仅放渠道固定出口 IP）；③ 内部后台（优先仅放生产内网走生产 VPN，确需公网域名则配白名单）；非法域名与直接 IP 访问返回 `444`。若前置阿里云 SLB/WAF，启用 `includes/real-ip.conf` 还原真实来源 IP。

#### 4.4 发布节点：`gitlab-runner (prod)`（测试机房 + 常驻生产 WireGuard）

| 项 | 做法 |
|---|---|
| 位置 | 部署在测试机房独立节点（本地千兆拉取 GitLab 代码与 Nexus 依赖，无需重复维护云端构建缓存） |
| 生产通道 | 宿主机通过 `wg-quick` 常驻连接生产 WireGuard（分配固定 IP `10.31.0.5`，设置 `PersistentKeepalive = 25`） |
| DNS 保护 | **必须不配置客户端 `DNS =` 项**（保留机房 `dnsmasq` 解析 `gitlab.renew.com` / `nexus.renew.com`；机房 `hosts.lan` 登记 `apollo-config-prod.renew.com` 指向生产内网 IP） |
| 生产侧白名单 | 生产 WireGuard 宿主机 `iptables` / 安全组对 `10.31.0.5` **仅放行 `k3s-prod:6443` + `apollo-config-prod:8605`**，明确拒绝访问生产数据库与主机 SSH |
| 安全约束 | 仅接 `tag: prod` + 受保护分支/Tag + `app.sh` 发布白名单；节点禁止普通研发 SSH 登录 |

#### 4.5 运维接入与安全加固：双 WireGuard（外部公共技能 `ssh-encrypted-access`）

> 完整部署步骤（SSH 一机一密 + `wg-easy:14` 多人分发 + VPC 跳板网关 + 跨界最小权限白名单 + 2GB Swap + 失联应急方案）统一由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担，下文仅列出本架构的网段与安全边界约定：

- **测试环境 VPN（非生产域）**：部署于测试机房边缘，地址池 `10.21.0.0/24`，推送机房 `dnsmasq` DNS，面向全体研发/测试/运维；**无法路由至生产 VPC**。
- **生产环境 VPN（生产域）**：部署于阿里云生产 VPC 独立边缘 ECS，地址池 `10.31.0.0/24`，推送阿里云 PrivateZone `100.100.2.136`（`AllowedIPs` 必须包含 `10.31.0.0/24,10.30.0.0/16,100.100.2.136/32`）。
- **阿里云安全组入方向铁律（仅留 3 条）**：
  - `TCP 80`（`0.0.0.0/0`，HTTP 301 → HTTPS）
  - `TCP 443`（`0.0.0.0/0`，`edge-nginx` HTTPS 统一入口）
  - `UDP <高位端口，如 58219>`（`0.0.0.0/0` 或收紧至 `<测试机房公网IP>/32`，WireGuard 隐身加密隧道；未带合法私钥的公网包静默丢弃）
  - **彻底封死公网 `22 (SSH)`、数据库、`6443 (K3s)`、`51821 (wg-easy UI)`**。
- **运维操作与应急兜底**：
  - 日常运维：连入生产 WireGuard 后本地直接 `kubectl`（直连 K3s `:6443`）、密钥 SSH 连接 ECS VPC 内网 IP（禁用密码登录），不部署独立 jumpbox。
  - 极端兜底：若 WireGuard 异常或故障锁死，使用阿里云控制台 **VNC / Workbench**（带 MFA，不依赖公网 22 端口）直接登录恢复。

#### 4.6 告警通道

| 通道 | 优先级 | 触发场景 |
|---|---|---|
| 钉钉 / 飞书 / 企业微信机器人（公网 Webhook） | 主 | 所有 P0 / P1 告警 |
| 阿里云邮件推送（公网 SMTP） | 备 | P0 告警双发 |
| 阿里云短信（可选） | 兜底 | 仅 critical 级别（生产 K3s / 数据库不可用） |

---

### P1 — 上线后 1 个月内补齐

#### 4.7 数据层托管或云盘快照

| 组件 | 推荐方案 | 说明 |
|---|---|---|
| MySQL | 阿里云 RDS MySQL 高可用版 | 跨 AZ + 自动备份 + 时间点恢复 |
| Redis | 阿里云 Tair / 云 Redis | HA + 持久化 + 监控 |
| MongoDB | 云 MongoDB 或 ECS 自建（挂独立 ESSD 数据盘 + 每日快照） | PrivateZone 统一管理 `mongodb-prod.renew.com` |
| RabbitMQ | ECS 自建（Quorum Queue + 独立 ESSD 数据盘 + 每日快照） | PrivateZone 统一管理 `rabbitmq-prod.renew.com`（AMQP `:5672` / UI `:15672`） |
| Consul | ECS 自建（3 节点 Raft + ACL + Gossip 加密） | PrivateZone 统一管理 `consul-prod.renew.com:8500` |

#### 4.8 备份与跨地域容灾

| 组件 | 备份策略 | 异地存储 |
|---|---|---|
| MySQL / RDS | 每日全量 + binlog 实时 | OSS 跨地域备份 |
| MongoDB | 每日 `mongodump` + 云盘快照 | OSS |
| RabbitMQ | 定义文件每周导出 + 云盘快照 | OSS |
| ACR | 跨地域镜像复制 | 多 Region |
| K3s etcd & Apollo MySQL | 定时快照 + 每日全量 | OSS |
| WireGuard PKI（参见 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 备份说明） | 加密离线备份 | 安全存储（禁止入 Git） |

---

### P2 — 持续优化

- **HA 演进**：K3s 3 节点控制面、MongoDB 3 节点副本集、RabbitMQ 3 节点 Quorum Queue、Consul 3 节点集群
- **密钥管理**：阿里云 KMS / HashiCorp Vault 逐步替代 `.env`
- **边界防护**：`edge-nginx (prod)` 前置阿里云 WAF + DDoS 高防（启用 `real-ip.conf`）
- **审计**：阿里云 ActionTrail + K3s API Server 审计日志归档 OSS

---

## 五、域名设计方案

> **原则**：内部域名（`*.renew.com`）永远不走公网 DNS；公网业务域名永远不进内部解析。

| 类别 | 命名规范 | 示例 | 解析路径 |
|---|---|---|---|
| ① 公网生产业务 | `*.{prodPublicDomain}` | `api.example.com`、`partner.example.com` | 公网 DNS → `edge-nginx (prod)` :443（按域名公开/白名单）→ K3s prod |
| ② 公网测试业务 | `*.{nonprodPublicDomain}` | `*.fat.api.example-uat.com` | 公网 DNS → `edge-nginx (nonprod)` :443 → K3s nonprod |
| ③ 内部统一域名 | `*.renew.com` | `mysql-prod.renew.com`、`rabbitmq-prod.renew.com:15672`、`grafana-prod.renew.com:3000` | 测试机房走 `dnsmasq`；生产 VPC 走阿里云 **PrivateZone** |

---

## 六、关键风险与缓解措施

| 风险 | 影响 | 缓解措施 |
|---|---|---|
| **跨界节点风险**（`runner-prod` / `Apollo Portal` 同时触达生产） | 若被入侵可能成为跳板 | 生产 WireGuard 侧按固定源 IP（`10.31.0.5` / `10.31.0.6`）做严格最小端口白名单（仅 `:6443`/`:8605`/`:8615`），禁访数据库与 SSH；两台节点禁止普通开发 SSH |
| **测试机房断网期配置/发版暂停** | 故障期无法变更配置或发版 | 业务完全不受影响（生产 Pod 直连 VPC 内 `apollo-config-prod:8605` + 开启本地缓存 `apollo.cache-dir`）；运维仍可通过生产 WireGuard 独立救火 |
| **UAT（Harbor）与 Prod（ACR）构建镜像不一致** | 两次构建存在依赖漂移可能 | 锁死 Maven/npm 版本（禁 SNAPSHOT）+ Dockerfile `FROM` 锁 digest + release 先在 `prod-staging` 验证 |
| **WireGuard 故障导致运维失联** | 无法经 VPN 进 VPC | 至少 2 名运维持独立配置；极端情况通过阿里云控制台 **VNC / Workbench**（MFA）直接进入恢复 |

---

## 七、灾备演练 SOP

**频率**：上线验收 1 次 + 每年 1 次，每次 ≤ 4 小时。

```
1. 演练准备：通知干系人，确认钉钉/邮件告警通道就位。
2. 模拟测试机房断网：临时断开测试机房与生产 WireGuard 的 2 个跨界客户端（runner-prod 与 Apollo Portal）。
3. 验证生产自治闭环：
   - [ ] 生产节点解析 mysql-prod.renew.com / rabbitmq-prod.renew.com / apollo-config-prod.renew.com 正常
   - [ ] 重启生产 Pod，验证从 ACR 拉镜像 + 直连 VPC 内 apollo-config-prod:8605 启动成功
   - [ ] 运维本地连入生产 WireGuard VPN，验证 kubectl get pods 正常
   - [ ] 运维浏览器打开 http://grafana-prod.renew.com:3000 与 http://rabbitmq-prod.renew.com:15672 正常
   - [ ] 验证公网业务 API、数据库读写、消息队列消费、钉钉+邮件告警均正常
   - [ ] 验证阿里云 VNC / Workbench 应急登录通道可用
4. 恢复与复盘：恢复 runner-prod 与 Apollo Portal 的生产 WireGuard 连接，验证 Portal PRO 环境与发版流水线恢复，归档报告。
```

---

## 八、部署方确认清单

| 类别 | 项 | 推荐默认 |
|---|---|---|
| 公网域名 | 生产公网主域 / 测试公网主域 | 独立拆分，与内部 `*.renew.com` 隔离 |
| 数据层 | MySQL / Redis / MongoDB / RabbitMQ / Consul | MySQL/Redis 优先云托管；MongoDB/RabbitMQ/Consul 自建或按需托管，统一入 PrivateZone |
| 镜像策略 | ACR 构建与跨地域复制 | `release` 构建直推 ACR + 跨地域复制 |
| 生产 WireGuard 入口 | UDP 安全组授权对象 | `0.0.0.0/0`（靠 WireGuard 隐身丢包，在家随时救火）或仅放测试机房出口 IP + 控制台应急加白 |
| 告警通道 | Webhook + SMTP + 短信 | 钉钉/飞书 + 公网 SMTP 必选，短信仅 critical |

---

## 附录 A：测试机房 vs 阿里云生产对照表

| 组件 | 自建测试机房（全局 + NonProd） | 阿里云生产 VPC（物理孤岛） |
|---|---|---|
| 内部 DNS | `dnsmasq`（`hosts.lan` 27 条 + 泛解析） | **阿里云 PrivateZone**（13 条精确记录） |
| 内部反代 | `infra-nginx`（仅全局与 NonProd，不含生产规则） | **不部署**（方案 B：PrivateZone + 生产 WG 带端口直连） |
| 镜像仓库 | Harbor 2.12 | **阿里云 ACR**（跨地域复制） |
| 代码 / 依赖私服 | GitLab EE / Nexus 3（机房独有） | 不部署（`runner-prod` 在机房本地拉取） |
| VPN 接入 | [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)（测试域 `10.21.0.0/24`） | [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)（生产域 `10.31.0.0/24`） |
| 配置中心 Apollo | nonprod 10 容器（含全局单门户 Portal） | prod 3 容器（独立 MySQL + Config `:8605` + Admin `:8615`） |
| 中间件 | 4 套独立 Docker Compose | 1 套独立（RDS/Tair 或 ECS 自建挂云盘快照） |
| K3s / LGT | 1 套共用（4 Namespace + env 标签） | 1 套独立（`prod` Namespace） |
| GitLab Runner | `runner-nonprod` + `runner-prod`（均放机房，后者挂生产 WG） | 不部署 |
| 公网入口 | `edge-nginx (nonprod)` | `edge-nginx (prod)`（按域名公开/白名单） |

## 附录 B：生产增量落地清单

| 组件 / 动作 | 内容 | 部署位置 |
|---|---|---|
| 阿里云 PrivateZone | 创建 `renew.com` 并录入 13 条生产内网解析 | 阿里云生产 VPC |
| 阿里云 ACR | 创建企业版实例、配置跨地域复制与 K3s `imagePullSecrets` | 阿里云 |
| 生产安全接入（[ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)） | SSH 一机一密 + 2GB Swap + 部署 `wg-easy:14`（`10.31.0.0/24`），推送 `100.100.2.136`，封死公网 `22` 端口 | 阿里云生产 VPC 边缘 ECS |
| 测试安全接入（[ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)） | SSH 一机一密 + 部署测试机房 `wg-easy:14`（`10.21.0.0/24`），推送机房 `dnsmasq` | 自建测试机房边缘 |
| 跨界节点白名单配置 | 为 `runner-prod`（`10.31.0.5`）与 `Apollo Portal`（`10.31.0.6`）配置 `wg-quick` 与生产侧最小端口白名单 | 机房节点 + 生产 WG |
| 生产安全组收口 | 仅保留 `TCP 80/443` + `UDP <WG端口>`，其余公网入站全删 | 阿里云控制台 |

---

## 版本历史

| 版本 | 日期 | 变更 |
|---|---|---|
| 1.0.0 | 2026-12-14 | 对齐 `architecture-blueprint.md` v2.0.0：落地「方案 B + 双 WireGuard VPN（`wg-easy:14`）」，取消跨域 IPSec 专线、公网 SSH 堡垒机与内网 `infra-nginx` 跨域反代生产 UI；运维连生产 WireGuard 通过 PrivateZone `域名:端口` 直连生产管理台；`runner-prod` 保留在测试机房经生产 WireGuard 单向发版（仅放 `:6443` + `:8605`），全局单门户 `Apollo Portal` 经生产 WireGuard 挂载 `PRO`（仅放 `:8605` + `:8615`）；应急兜底统一为阿里云 VNC / Workbench |
| 0.5.0 | 2026-04-28 | 明确 `apollo-config-prod.renew.com:8605` 由 PrivateZone 直连，消除业务启动闭环跨域风险 |
