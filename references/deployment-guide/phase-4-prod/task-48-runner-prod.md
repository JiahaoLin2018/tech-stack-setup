# Task 48 — GitLab Runner 生产部署（一站式）

> 一站式部署生产 CI/CD 执行环境。对应 architecture-blueprint.md 第五部分阶段四 4-10。

## 前置条件

| 条件 | 说明 |
|------|------|
| 前置 task | task-03（GitLab）+ task-04（Nexus）+ 阿里云 ACR + task-41（K3s prod）+ task-47（Apollo prod）+ 生产 WireGuard（由外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 部署） |
| 环境要求 | 部署于测试机房独立节点（本地高速拉取 GitLab 与 Nexus）；常驻连接生产 WireGuard（固定 IP `10.31.0.5`，忽略生产 DNS 推送） |
| 注册凭证 | GitLab → Settings → CI/CD → Runners 获取的 `glrt-` Token |

## 架构约束

- B 类域级共用（Runner tag = `prod`），部署于测试机房独立节点，作为唯一发版跨界机单向连生产 WireGuard
- 生产侧防火墙/安全组对 `10.31.0.5` **仅放行生产 `k3s-prod:6443` 与 `apollo-config-prod:8605`**，严禁访问生产数据库与 SSH
- 一站式吸收 CI Job 执行环境（与 task-33 nonprod 结构一致）；镜像推送至 **阿里云 ACR**
- OTel Java Agent v2.26.1 由本 task 统一管理：宿主机 `/opt/tech-stack/cicd/opentelemetry-javaagent.jar`，volumes 挂载到 CI 容器 `/opt/otel/`
- Runner 18.x 注册不接受 `--locked` / `--run-untagged` / `--tag-list`，必须在 GitLab UI 配置
- app.sh / app-aliyun-prod.sh 的 env→domainEnv 映射对 prod 生效：env=prod → domainEnv=prod，OTLP endpoint = `http://otel-prod.renew.com:4317`
- 阿里云生产模式上传 `setup-gitlab-runner/references/app-aliyun-prod.sh`（推阿里云 ACR + VPC 内网拉取）；同机房自建生产上传 `app.sh`；两套脚本生产环境均统一注入 `apollo.meta=http://apollo-config-prod.renew.com:8605`（直连 `:8605`，不经 `infra-nginx`）

## 一站式产出物（`/opt/tech-stack/cicd/`）

| 文件 | 说明 |
|------|------|
| `app.sh` | CI Job 部署脚本（阿里云生产源自 `app-aliyun-prod.sh`；自建生产源自 `app.sh`） |
| `settings.xml` | Maven 镜像到 Nexus |
| `kubeconfig` | task-41 K3s prod 生成 |
| `kubectl-bin` / `jq-static` / `docker-static` | 静态二进制三件套 |
| `opentelemetry-javaagent.jar` | OTel Agent v2.26.1 |

## 关键 .env 配置

| 变量 | 值 |
|------|---|
| `RUNNER_ENV` | `prod` |
| `RUNNER_TAG` | `prod` |
| `GITLAB_URL` | `http://gitlab.renew.com`（与 GitLab 同在测试机房，内网本地高速拉取） |
| `RUNNER_REGISTRATION_TOKEN` | `glrt-xxx`（生产专用 Token） |
| `HARBOR_PASSWORD` | Harbor robot account 密码 |
| `NEXUS_PASSWORD` | Nexus CI 用户密码（settings.xml sed 替换使用） |
| `RUNNER_NAME` | Runner 名称，默认 `gitlab-runner-01` |
| `RUNNER_CONCURRENT` | 默认 2，按 Pipeline 并发量按需调整 |
| `RUNNER_DOCKER_IMAGE` | 默认镜像，默认 `maven:3.9-eclipse-temurin-21` |
| `RUNNER_DOCKER_PULL_POLICY` | 默认 `if-not-present` |
| `RUNNER_DOCKER_PRIVILEGED` | 默认 `false` |

## 部署命令

```bash
/setup-gitlab-runner start --host <RUNNER_PROD_IP> --env prod --user <USER> --password <PASS>
/setup-gitlab-runner verify --host <RUNNER_PROD_IP> --env prod --user <USER> --password <PASS>
```

## 验证标准

- [ ] GitLab → Runners 显示 Runner 在线，tag = `prod`
- [ ] `gitlab-runner verify` 返回 `is alive`
- [ ] cicd 三件套齐全
- [ ] Harbor 中已存在生产基础镜像（Runner 已推送）
- [ ] 生产 K3s Namespace `prod` 可被 kubeconfig 访问

## 资源建议

| 内存 | CPU | 磁盘 |
|------|-----|------|
| 4 GB+ | 2-4 核 | 100 GB+ |

## 并行说明

必须在 task-03/04/05/41/46/40/47 全部就绪后部署。

## 注意事项

- 生产 Runner 必须独立节点，与非生产无任何互通
- Pipeline 中 `tags: [prod]` 必须明确声明，禁止误投递
- Harbor robot account 推荐用于生产（避免 admin 密码外泄）
- 生产部署前建议代码审计 + 灰度发布策略

## 后续步骤

- task-49（edge-nginx prod）放行公网流量
- task-50（上线验证）
