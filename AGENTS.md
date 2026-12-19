# Tech Stack Setup — 项目上下文

> 基于 Docker Compose + K3s 混合架构的 FinTech 级多环境隔离微服务技术栈。
> 每个服务对应一个 `setup-*` skill，通过 SSH（Python paramiko）远程部署。
> 架构权威：[architecture-blueprint.md](architecture-blueprint.md) v2.0.0。本文件是 AI 决策上下文，仅保留跨服务/全局信息。

## 架构总览

```
┌─────────────────────────────────────────────────────────────────────────┐
│    FinTech 双域物理孤岛架构（无论自建机房还是上云，均遵循同一套布局）     │
├───────────────────────────────────┬─────────────────────────────────────┤
│  非生产域（测试机房 / 非生产 VPC） │  生产域（物理孤岛：阿里云/独立机房） │
│  ① 测试域独有（生产不部署）:       │  ① 生产对标底座（1:1 替代测试底座）: │
│    infra-nginx (:80/:2222 零生产) │    生产 DNS (PrivateZone/独立DNS)   │
│    GitLab EE · Nexus OSS          │    生产镜像库 (ACR/独立生产Harbor)  │
│  ② 测试底座（与生产 1:1 对标）:    │  ② 生产运行层 PROD:                 │
│    dnsmasq (27条) · Harbor        │    K3s prod (10.32/10.33)           │
│  ③ 非生产运行层 (DEV/SIT/FAT/UAT): │    Apollo PRO (:8605/:8615+独立DB)  │
│    K3s nonprod · LGT + Grafana    │    LGT + Grafana prod (:3000)       │
│    4 套独立中间件 ×5               │    生产独立中间件 ×1                 │
│    Apollo ×4 + ★Portal (10.31.0.6)│    WireGuard prod (10.31.0.0/24)    │
│    runner-nonprod +               │  ③ 安全边界（无 prod-infra-nginx）: │
│    ★runner-prod (10.31.0.5)       │    公网仅 TCP 80/443 + 1个隐身 UDP  │
│    WireGuard nonprod (10.21/24)   │    运维 WG 后 域名:端口 直连 UI      │
└─────────────────┬─────────────────┴──────────────────▲──────────────────┘
                  │ 唯二单向跨界（生产→测试 = 0）       │
                  └─► ★runner-prod (:6443/:8605+ACR) & ★Apollo Portal (:8605/:8615)
```

> **核心隔离思想（云/机房无关）**：无论非生产域和生产域各自采用自建机房还是公有云，都必须严格按此布局隔离——测试域独享 `infra-nginx :80/2222` / `GitLab` / `Nexus` / `Apollo Portal` / 双 `GitLab Runner`；生产域不部署 `infra-nginx`，自持独立 DNS + 镜像仓库 + `Apollo PRO` + 独立 WireGuard，对非生产域**零反向依赖**，彻底保障服务隔离性与可靠性。详见 [architecture-blueprint.md](architecture-blueprint.md) 与 [cloud-migration-reference.md](cloud-migration-reference.md)。

## 硬约束

> AI 执行任何操作前必须遵守，违反即为 bug。

| 约束 | 说明 |
|------|------|
| 远程连接 | `actions/*.md` 用 `ssh`/`scp`/`sshpass` 命令展示部署步骤（便于人类阅读）；**AI 实际执行部署时统一通过 Python paramiko 库**调用：远程命令用 `SSHClient.exec_command()`、文件上传用 `SFTPClient.put()`，禁止把 actions 里的命令字符串直接 shell 执行 |
| 文件上传（含 `${VAR}`） | AI 实际执行部署时用 `paramiko.SFTPClient.put()` 文件复制；**禁止** `sftp.open('w')` 字符串写入（会让 shell 在远端展开 `${VAR}` 致密码/路径变量为空） |
| 配置渲染 | 普通服务用 `.tpl` + `envsubst`；**Nginx 服务（infra-nginx / edge-nginx）禁止 envsubst**，必须用 Python 正则替换（防止吞掉 `$host` `$remote_addr` 等内置变量） |
| DNS 优先 | 测试机房以 `dnsmasq` 为基石最先部署；生产 VPC 以 **阿里云 PrivateZone** 为解析基石，不反向依赖机房 `dnsmasq` |
| 域名替代 IP | 除以下 4 类合理例外外，所有配置/文档/脚本禁止硬编码 IP：① `setup-dns` 的 `hosts.lan`（DNS 映射源）② `setup-infra-nginx` upstream 后端（避免循环依赖）③ `setup-k3s` CoreDNS 转发目标（转发目标本身就是 DNS 服务器 IP）④ K3s `kubeconfig` 中 API Server 地址（K3s 内部组件通信） |
| 密码占位符 | 所有密码使用 `CHANGE_ME_*` 占位符，部署前必须替换 |
| `.env` 安全 | 包含敏感信息，已 `.gitignore`，禁止提交 |
| K3s 定位 | **仅作无状态业务应用运行底座**（前端 / Gateway / Spring Boot 微服务），所有中间件 / LGT 栈 / Apollo / GitLab Runner / WireGuard 全部在 K3s **外部**独立 Docker Compose |
| 干净服务器假设 | `setup-*` 遇到端口/资源冲突只检测和通知，不做系统级修改 |

## 服务注册表

> 多环境部署次数与 `--env` 契约见 architecture-blueprint.md 附录 B（B.1 部署次数 + B.2 参数契约）。

| 分层 | 服务 | Skill | 版本 | 端口 | 域名 | 用途 |
|------|------|-------|------|------|------|------|
| **全局共享层（测试机房独有）** ||||||
| DNS | dnsmasq | `setup-dns` | latest | 53 / 5380 | `dns.renew.com`（Web UI） | 测试机房局域网 `*.renew.com` 域名解析（生产对标阿里云 PrivateZone） |
| 内部入口 | infra-nginx | `setup-infra-nginx` | nginx 1.27 | 80 / 2222 / 8082 | 无（代理入口） | 测试机房内部 Web UI 统一反代 + SSH/Docker stream 透传 + 非生产业务内网直达 K3s（**不反代生产**） |
| 研发支撑 | GitLab EE | `setup-gitlab` | 17.8 | 8929 / 8443 / 2222 | `gitlab.renew.com` | 代码托管 + CI/CD（企业版，含许可证激活） |
| 研发支撑 | Nexus | `setup-nexus` | 3.87 OSS | 8081 / 8082 | `nexus.renew.com` | Maven 私有仓库 + Docker Registry |
| 研发支撑 | Harbor | `setup-harbor` | 2.12 | 8880 | `harbor.renew.com` | 测试环境 Docker 镜像仓库（生产对标阿里云 ACR） |
| **环境级独立层（A 类，5 套：dev/sit/fat/uat/prod）** ||||||
| 数据存储 | MySQL | `setup-mysql` | 8.4 LTS | 3306 / 9104(Exporter) | `mysql-{env}.renew.com` | 业务主数据库（生产可替换为阿里云 RDS） |
| 数据存储 | Redis | `setup-redis` | 8.0-alpine | 6379 / 9121(Exporter) | `redis-{env}.renew.com` | 缓存 / 分布式锁 / 会话；ACL 三类用户（生产可替换为 Tair） |
| 数据存储 | MongoDB | `setup-mongodb` | 8.0 | 27017 / 9216(Exporter) | `mongodb-{env}.renew.com` | 文档数据库；启用 `security.authorization` |
| 消息中间件 | RabbitMQ | `setup-rabbitmq` | 4.0-mgmt | 5672 / 15672(UI) / 15692(Metrics) | `rabbitmq-{env}.renew.com`（AMQP；生产 UI 直连 `:15672`，非生产 UI 走 `rabbitmq-{env}-ui.renew.com`） | 异步消息 / Quorum Queue |
| 服务治理 | Consul | `setup-consul` | 1.20 | 8500 / 8600 | `consul-{env}.renew.com`（API；生产 UI 直连 `:8500`，非生产 UI 走 `consul-{env}-ui.renew.com`） | 服务注册与发现，作为 Prometheus consul_sd 源 |
| **域级共用层（B 类，2 套：nonprod/prod）** ||||||
| 业务应用 | K3s | `setup-k3s` | v1.32 | 6443 / 8083 | `k3s-{nonprod\|prod}.renew.com:8083` | 业务应用编排平台（前端 / Gateway / 微服务） |
| 可观测性 | OTel Collector | `setup-otel-collector` | 0.120.0 | 4317(gRPC) / 4318(HTTP) / 8888(self) | `otel-{nonprod\|prod}.renew.com` | Traces/Logs 统一接收网关，路由到 Tempo/Loki |
| 可观测性 | Tempo | `setup-tempo` | 2.7.0 | 3200 / 14317 / 14318 | `tempo-{nonprod\|prod}.renew.com` | 分布式链路追踪后端 |
| 可观测性 | Loki | `setup-loki` | 3.5.0 | 3100 | `loki-{nonprod\|prod}.renew.com` | 日志聚合后端，原生 OTLP 接收 |
| 可观测性 | Prometheus + Alertmanager | `setup-prometheus` | v3.2 / v0.28 | 9090 / 9093 | 非生产 UI 走 `*-nonprod-ui`；生产直连 `prometheus-prod.renew.com:9090` / `alertmanager-prod.renew.com:9093` | 指标采集 + 告警 |
| 可观测性 | Grafana | `setup-grafana` | 11.4 | 3000 | 非生产：`grafana-nonprod-ui.renew.com`；生产：`grafana-prod.renew.com:3000` | 统一可视化看板（Trace↔Log↔Metrics 三向跳转） |
| 研发支撑 | GitLab Runner | `setup-gitlab-runner` | 17.8 | 无暴露端口 | — | 均部署于测试机房；`runner-prod` 常驻生产 WireGuard 推 ACR 并发布生产 K3s |
| 接入层 | edge-nginx | `setup-edge-nginx` | nginx 1.27 | 80 / 443 | `*.{env}.{web\|api}.renew.com` | 公网业务流量入口（DMZ 区），按域名区分公开/IP 白名单 |
| **外部公共技能（安全接入，独立仓库）** ||||||
| 安全接入 | SSH + WireGuard VPN | [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | wg-easy v14 | 高位 UDP / 127.0.0.1:51821 | — | SSH 一机一密 + 双域独立 WireGuard（测试 `10.21.0.0/24` / 生产 `10.31.0.0/24`）+ VPC 跳板网关 + 跨界最小权限白名单 + 2GB Swap + 失联应急 |
| **D 类合并部署** ||||||
| 服务治理 | Apollo | `setup-apollo` | 2.5.0 + mysql 8.4 | 8070(Portal) / 8601-8605(Config) / 8611-8615(Admin) | `apollo.renew.com`（全局单门户）/ `apollo-config-{env}.renew.com`（生产直连 `:8605`） | nonprod 10 容器（含 Portal，经生产 WG 挂 PRO）；prod 3 容器（独立 MySQL） |
| **E 类业务接入指导** ||||||
| 研发支撑 | CI/CD 接入指导 | `setup-cicd` | — | — | — | demo 端到端验证 + integrate.md 业务接入指南（不部署基础设施，不接受 `--env`） |

## 多环境隔离策略

> 对照 architecture-blueprint.md 附录 B.2 的 `--env` 参数契约。

| 分类 | 适用 Skill | `--env` 取值 | 默认值 | 实例数 | 隔离策略 |
|------|-----------|------------|-------|-------|---------|
| **A 环境级完全独立** | mysql / redis / mongodb / rabbitmq / consul | `dev\|sit\|fat\|uat\|prod` | `dev` | 各 5 套 | 每环境独立物理实例，无任何数据交集 |
| **B 域级共用 + 生产独立** | k3s / loki / prometheus / tempo / otel-collector / grafana / gitlab-runner / edge-nginx | `nonprod\|prod` | `nonprod` | 各 2 套 | 非生产 4 环境共用 1 套，生产阿里云 VPC 物理孤岛独立 1 套 |
| **C 全局唯一** | dns / infra-nginx / gitlab / nexus / harbor | 不接受 | — | 各 1 套 | 仅部署在测试机房，传入 `--env` 即报错退出 |
| **D Apollo 特殊合并** | apollo | `nonprod\|prod` | `nonprod` | 2 套 | nonprod ×1（10 容器：Portal + 4 Config + 4 Admin + 1 MySQL）；prod ×1（3 容器：Config + Admin + 独立 MySQL） |
| **E 业务接入指导** | cicd | 不接受（action: `demo\|integrate`） | — | 0 | 无远程基础设施部署 |

> A/B/D 类 skill 的 `actions/start.md` 必须解析 `--env` 并切换容器名 / 部署目录 / 域名 / `.env`；C/E 类传入 `--env` 立即报错退出。

## 域名寻址与双 WireGuard 网段

### 全域私网 CIDR 规划

| 区域 | 业务/主机网段 | WireGuard 池 | K3s Pod / Service |
|---|---|---|---|
| 自建测试机房 | `10.20.0.0/16` | `10.21.0.0/24` | `10.22.0.0/16` / `10.23.0.0/16` |
| 阿里云生产 VPC | `10.30.0.0/16` | `10.31.0.0/24` | `10.32.0.0/16` / `10.33.0.0/16` |

### 域名解析分工（方案 B）

| 区域 | 解析引擎 | 记录清单 | 说明 |
|---|---|---|---|
| **测试机房直连（27 条）** | `dnsmasq` `hosts.lan` | 非生产 4 环境中间件 ×5（20 条）+ 非生产域级直连（6 条：`otel/loki/tempo/prometheus/alertmanager/k3s-nonprod`）+ `apollo-config-prod.renew.com`（1 条，供 Portal/Runner 经生产 WG 直连 `:8605`） | Pod 直连数据端口 |
| **测试机房 Web UI** | `dnsmasq` 泛解析 → `infra-nginx` | `gitlab` / `nexus` / `harbor` / `dns` / `apollo` / `apollo-config-{dev,sit,fat,uat}` / `*-nonprod-ui` / `{consul,rabbitmq}-{dev,sit,fat,uat}-ui` / 非生产业务域名 | 仅测试机房内网与测试 WireGuard 可访问，**不含生产** |
| **生产 VPC 全部内网（13 条）** | **阿里云 PrivateZone** | `mysql-prod` / `redis-prod` / `mongodb-prod` / `rabbitmq-prod` / `consul-prod` / `otel-prod` / `loki-prod` / `tempo-prod` / `prometheus-prod` / `alertmanager-prod` / `grafana-prod` / `k3s-prod` / `apollo-config-prod` | Pod 直连数据端口；运维连生产 WireGuard（自动推送 `100.100.2.136`）后 `域名:端口` 直连 UI |

## 部署顺序（五阶段）

> 对照 architecture-blueprint.md 第五部分。同阶段任务可并行；阶段间严格串行。

| 阶段 | 任务编号 | 部署内容 | 关键说明 |
|------|---------|---------|---------|
| **一 全局基建** | 1-1 | `setup-dns` | 测试机房 DNS 基石，配置 `hosts.lan`（27 条）与泛解析 |
| | 1-2 | `setup-infra-nginx` | 预配置全局与非生产全部反代规则（不含生产） |
| | 1-3 ~ 1-5 | `setup-gitlab` / `setup-nexus` / `setup-harbor` | 三者无相互依赖，全部并行 |
| **二 配置中心** | 2-1 | `setup-apollo --env nonprod` | 一次拉起 10 容器：MySQL + 全局单门户 Portal + 4 环境 Config/Admin |
| **三 非生产建设** | 3-1 ~ 3-5 | mysql/redis/mongodb/rabbitmq/consul × 4 nonprod env | dev/sit/fat/uat 各环境独立中间件 |
| | 3-6 | `setup-k3s --env nonprod` | CoreDNS 转发 `.renew.com` 到 `dnsmasq`；4 Namespace |
| | 3-7 | LGT nonprod（5 个 LGT skill `--env nonprod`） | 顺序：tempo + loki → prometheus → grafana + otel-collector |
| | 3-8 ~ 3-10 | `setup-gitlab-runner --env nonprod` + `setup-cicd` | Runner + 模板导入 + Demo 端到端验证 |
| | 3-12 ~ 3-13 | `setup-edge-nginx --env nonprod` + 外部技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | 非生产 DMZ 公网入口 + 测试机房 SSH 加密接入与 WireGuard VPN（`10.21.0.0/24`） |
| **四 生产防线** | 4-1 ~ 4-5 | 生产中间件 + 阿里云 PrivateZone + 阿里云 ACR | 生产数据层（RDS/Tair 或自建）与生产本地 DNS / 镜像库 |
| | 4-6 ~ 4-7 | `setup-apollo --env prod` + Portal 跨生产 WG 挂载 PRO | 生产 3 容器独立 MySQL；Portal 宿主机连生产 WG（固定 IP `10.31.0.6`，仅放 `:8605/:8615`） |
| | 4-8 ~ 4-10 | `setup-k3s --env prod` + LGT prod + 外部技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | K3s CoreDNS 指向 PrivateZone (`100.100.2.136`)；生产 WireGuard（`10.31.0.0/24`）就绪后封死公网 22 端口 |
| | 4-11 | `setup-gitlab-runner --env prod` | 部署在测试机房，常驻生产 WG（固定 IP `10.31.0.5`，忽略 DNS 推送，仅放 `:6443/:8605`），推 ACR |
| **五 外网放行** | 5-1 ~ 5-2 | `setup-edge-nginx --env prod` + 公网 DNS 解析 | 阿里云安全组仅放行 `TCP 80/443` + `UDP <WG端口>`；按域名配置公开与渠道/后台白名单 |

> 本仓库总计约 **42 次** `setup-*` 调用；双域 SSH 加密接入与 WireGuard VPN 由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担（详见架构蓝图附录 B.1）。

## 跨服务配置绑定

> 完整跨节点连接清单见 [references/configuration-reference.md](references/configuration-reference.md)。

| 配置项 | 设置方 | 消费方 | 默认值 | 说明 |
|-------|-------|-------|--------|------|
| `DNS_SERVER_IP` | setup-dns / PrivateZone | 测试 K3s CoreDNS / 生产 K3s CoreDNS | 测试：dnsmasq IP；生产：`100.100.2.136` | CoreDNS 转发目标 |
| `INFRA_NGINX_IP` | setup-dns `.env` | dnsmasq `address=/.renew.com/` | infra-nginx 节点 IP | 测试机房泛解析兜底 |
| `GITLAB_HOST` / `NEXUS_HOST` / `HARBOR_HOST` | 全局服务 | setup-infra-nginx | 各自内网 IP | 仅测试机房内网 |
| `APOLLO_HOST` | setup-apollo nonprod | setup-infra-nginx | nonprod 节点 IP | 反代 Portal `:8070` 与非生产 Config `:8601-8604` |
| `apollo-config-prod.renew.com:8605` | setup-apollo prod + 生产 DNS | 生产 Pod / Apollo Portal / `runner-prod` | 直连 `:8605` | 方案 B 不走 `infra-nginx`；`app.sh` 与 `app-aliyun-prod.sh` 生产统一注入 `:8605` |
| `MYSQL/REDIS/MONGODB/RABBITMQ/CONSUL` | 各环境中间件 | 业务 Pod / Prometheus | `{svc}-{env}.renew.com` | 测试走 `hosts.lan`；生产走 PrivateZone |
| `OTEL/TEMPO/LOKI/PROMETHEUS/ALERTMANAGER` | LGT 栈 | 业务 Pod / Grafana | `{svc}-{nonprod\|prod}.renew.com` | 生产 UI 经生产 WG 带端口直连 |
| WireGuard 推送 DNS | [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) | VPN 客户端 | nonprod：机房 dnsmasq；prod：`100.100.2.136` | `runner-prod` 与 `Apollo Portal` 客户端不配置 DNS 项，保留机房解析 |
| `K3S_{NONPROD\|PROD}_TRAEFIK_HOST` | setup-k3s | setup-edge-nginx（测试另含 infra-nginx） | `k3s-{nonprod\|prod}.renew.com:8083` | 必须用真实节点 IP，不可 `127.0.0.1` |
| OTel Java Agent jar v2.26.1 | setup-gitlab-runner | 业务 Pod（K8s volumes 挂载） | `/opt/tech-stack/cicd/opentelemetry-javaagent.jar` | 跨 JDK 8~21 通用，方案 B 兜底 |

## 版本兼容矩阵

> 业务框架 → 基础设施版本。详见 architecture-blueprint.md 附录 A。

| 业务框架 | 版本 | 对应基础设施 |
|---------|------|------------|
| JDK | 21（主力）/ 11（兜底） | 21 用于 Spring Boot 3.x 方案 A；11 用于 Spring Boot 2.x 方案 B |
| Spring Boot | **3.5.x（主力）** / 2.7.x（兜底） | 3.x 用 Micrometer + OTel Bridge；2.x 用 OTel Java Agent |
| Spring Cloud | 2025.0.0 (Northfields) | Consul 1.20 |
| Apollo Client | 2.4.0 | Apollo 2.5.0 |
| Redisson | 4.3.0 | Redis 8.0 |
| Spring AMQP | 4.x | RabbitMQ 4.0 |
| Spring Data MongoDB | 4.4.x | MongoDB 8.0 |
| Micrometer Tracing / Prometheus | 1.4.x | 方案 A 链路桥接 + `/actuator/prometheus` |
| OpenTelemetry SDK / Java Agent | 1.45+ / v2.26.1 | 方案 A Bridge / 方案 B Agent |

## 架构决策记录

| 决策 | 结论 |
|------|------|
| K3s + Docker Compose 混合架构 | 业务应用在 K3s（自动扩缩容/自愈），中间件 / LGT / Apollo / Runner / WireGuard 全部在 K3s 外部 Docker Compose |
| 云/机房无关的双域物理孤岛法则 | 无论非生产域与生产域各自采用自建机房还是公有云，均严格保持同一隔离布局：测试域独有 `infra-nginx :80/2222`/GitLab/Nexus/Portal/双 Runner，`dnsmasq`/`Harbor` 1:1 对标生产独立 DNS（PrivateZone/独立 dnsmasq）与镜像仓库（ACR/独立 Harbor），生产零反向依赖 |
| 方案 B：生产退出 `infra-nginx` | 测试域 `infra-nginx` 不代理任何生产服务；生产域不部署 `prod-infra-nginx`；生产 13 条内网域名由生产独立 DNS 管理，运维连生产 WireGuard 后 `域名:端口` 直连 UI |
| 双 WireGuard VPN 与 SSH 加密接入 | 统一由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 承担 SSH 一机一密 + `wg-easy:14` 双域隔离（测试 `10.21/24` / 生产 `10.31/24`）+ VPC 跳板网关 + 跨界最小权限白名单 + 2GB Swap + 失联应急；生产安全组仅开放 `TCP 80/443` + 1 个隐身 UDP，封死公网 `22`/DB/K3s |
| 唯二跨界单向通道 | 仅 `runner-prod`（`10.31.0.5`，仅放 `:6443/:8605`）与全局单门户 `Apollo Portal`（`10.31.0.6`，仅放 `:8605/:8615`）连生产 WireGuard，生产对机房零反向依赖 |
| Apollo 一次到位合并部署 | nonprod 10 容器（含全局单门户 Portal）+ prod 3 容器（独立 MySQL），生产 Pod 经 PrivateZone 直连 `apollo-config-prod.renew.com:8605` |
| LGT env 标签隔离 & 双方案 OTel | nonprod LGT 通过 `OTEL_RESOURCE_ATTRIBUTES=deployment.environment={env}` 隔离 4 环境；Metrics 强制由 Prometheus 拉取（`OTEL_METRICS_EXPORTER=none`） |
| edge-nginx 按域名分流 | 公网 443 按域名区分公开业务 / 上下游渠道 IP 白名单 / 内部后台白名单，未登记域名返回 `444`；前置 SLB/WAF 时启用 `real-ip.conf` |

## 项目约定

- **偏向谨慎而非速度**：基础设施部署是高副作用操作，任何破坏性 / 跨机器 / 跨环境动作前主动停下确认
- 每个 skill 结构：`SKILL.md` + `actions/` + `references/`（含 `pitfalls.md`）+ `README.md` + `install.sh`
- 部署目录：`/opt/tech-stack/<service>/` 或多环境 `/opt/tech-stack/<service>-{env}/`
- 容器命名：`tech-<service>` 或多环境 `tech-<service>-{env}`
- 所有密码使用 `CHANGE_ME_*` 占位符；按 `{服务缩写}{角色}_{16位随机}` 规则生成
- **正向描述原则**：所有 skill 文件和 summary 文件只写"现在该怎么做"。禁止写演进史、新旧对比、复查痕迹
- **踩坑沉淀**：部署 / 运维踩坑统一写入对应 skill 的 `references/pitfalls.md`
- 提问偏好：使用 AskUserQuestion 问卷形式向用户提问，不用纯文本列表
- 必要的英文参数增加中文注释；变量名已清晰的不加

## 文档索引

| 主题 | 路径 | 何时读取 |
|------|------|---------|
| 架构蓝图（最终权威） | [architecture-blueprint.md](architecture-blueprint.md) | 任何架构决策前必读全文 |
| 生产上云自治方案 | [cloud-migration-reference.md](cloud-migration-reference.md) | 阿里云生产 VPC 自治化、PrivateZone、ACR、双 WireGuard 落地 |
| references 索引 | [references/README.md](references/README.md) | 文档导航、分层架构图 |
| 网络架构 | [references/network-architecture.md](references/network-architecture.md) | 双入口流量路径、双 WireGuard、PrivateZone 与 dnsmasq 规范 |
| 配置参考 | [references/configuration-reference.md](references/configuration-reference.md) | 跨节点连接清单、环境变量全表 |
| 部署原则 | [references/deployment-principles.md](references/deployment-principles.md) | 核心原则、Docker / 内核参数 / Exporter / 密码规则 |
| 可观测性数据流 | [references/observability-pipeline.md](references/observability-pipeline.md) | OTel → Tempo/Loki/Prometheus 数据流与双方案接入 |
| 请求生命周期 | [references/request-lifecycle.md](references/request-lifecycle.md) | 端到端案例，新人入门 |
| 资源规划 | [references/resource-planning.md](references/resource-planning.md) | 资源估算、高可用演进路径、备份策略 |
| 部署指南模板库 | [references/deployment-guide/](references/deployment-guide/) | 五阶段 task 模板库 |
| 老机房参考与迁移脚本 | [references/idc-legacy-reference/](references/idc-legacy-reference/) | **历史资料归档（已脱敏）**：GitLab/Nexus 迁移脚本、备份脚本参考、旧集群 HA 参数参考（**非现行部署标准**） |
| Spring Boot 接入 | [setup-cicd/actions/integrate.md](setup-cicd/actions/integrate.md) | 业务服务接入全套基础设施 |
| Spring Boot 部署规范 | [setup-gitlab-runner/references/app-sh-spec.md](setup-gitlab-runner/references/app-sh-spec.md) | app.sh 生成的 K8s 资源结构 |

## 文档同步规范

> 新增 / 删除 / 修改服务时按下表检查，避免文档间漂移。

| 触发动作 | 同步检查范围 |
|---------|------------|
| 新增 / 删除服务 | 本文件（`CLAUDE.md` 与 `AGENTS.md` 同步）→ `README.md` → `references/README.md` → `architecture-blueprint.md` 附录 A/B |
| 修改部署顺序 / 跨服务依赖 | 本文件 → `references/deployment-principles.md` → `architecture-blueprint.md` 第五部分 |
| 修改版本号 | 本文件 → `architecture-blueprint.md` 附录 A → 对应 skill 的 `SKILL.md` / `.env.example` |
| 调整 `--env` 契约 | 本文件 → `architecture-blueprint.md` 附录 B.2 → 对应 skill `actions/start.md` |
| 新增安全要点 | `README.md`「安全加固检查清单」 → 对应 skill 的 `README.md` / `pitfalls.md` |
