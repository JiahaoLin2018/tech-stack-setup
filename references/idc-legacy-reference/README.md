# 老机房历史参考与迁移脚本（已脱敏归档）

> **重要定位**：本目录归档自老机房历史部署资料（原文结构与脚本逻辑保留供参考，**仅对真实密码、Token、公网 IP 做了脱敏替换**）。
> **本目录不是现行部署标准**——当前基础设施部署请以项目根目录 [architecture-blueprint.md](../../architecture-blueprint.md)（v2.0.0）与各 `setup-*` Skill 为准。

---

## 目录内容与参考价值

| 文件 / 目录 | 内容 | 推荐参考用途 |
|---|---|---|
| [各服务部署命令.md](各服务部署命令.md) | CentOS 7 裸机手工安装记录（MySQL / PowerDNS / Nginx / Harbor / Nexus / Apollo / GitLab / K3s HA / Rancher / Consul 3 节点 / RabbitMQ 3 节点 / Redis / MongoDB 3 节点） | 仅作**高可用集群参数参考**（K3s `--cluster-init`、Consul 3 节点 Raft+Gossip、MongoDB 副本集 `keyFile`、RabbitMQ 集群加入）；勿直接照抄 CentOS 7 / 老版本命令 |
| [网络拓扑.jpg](网络拓扑.jpg) | 老机房物理网络与网段规划参考（公网 IP 已打码） | 参考私网 CIDR 切分思路（内网 / VPN / K3s Pod & Service 互不重叠） |
| [服务架构.jpg](服务架构.jpg) | 老机房服务交互图（含 ELK / Filebeat / Consul Sidecar / Rancher） | 了解旧架构脉络（现行已升级为 LGT + OTel、无 Sidecar、WireGuard） |
| `可能用到的脚本/gitlab/` | `copy_code.py`、`copy_issues.py`、`cleanup_issues_labels_uploadImg.py` | **高价值**：跨 GitLab 整组迁移代码、Issues、Labels、评论与图片转存，以及孤立附件 Rails 清理 |
| `可能用到的脚本/nexus_copy.py` | Nexus Maven 仓库迁移脚本（支持路径过滤与断点续传） | **高价值**：老 Nexus 构件迁入新 Nexus |
| `可能用到的脚本/数据库备份/` | `mysql.backup.sh`、`mongo.backup.sh` | 7 天滚动备份与日志记录逻辑参考（使用前须修复下述已知坑） |
| `可能用到的脚本/ci/` | `java.sh`、`html.sh`、`nodejs.sh`、`deregister.sh`、`ding_ci_alert.sh` | 参考 `nodejs.sh` 的 Node.js 后端 CI 与 Corepack 切换逻辑、以及 `deregister.sh` 按实例 Service ID 注销 Consul 的思路 |
| `可能用到的脚本/openvpn_client_mgt.sh` | OpenVPN EasyRSA 证书管理脚本 | 历史参考（现行架构已统一采用外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access) 的 WireGuard 方案替代 OpenVPN） |
| `可能用到的脚本/consul_d.bat` | Windows 下手动注销 Consul 服务批处理 | 应急参考 |

---

## 脱敏说明

归档前已将以下真实敏感信息替换为 `CHANGE_ME_*` 占位符（原始源文件未改动）：
- GitLab Personal Access Token（`gitlab/*.py`）
- Nexus / Harbor / MySQL / MongoDB 账号密码与内网主机地址
- 钉钉机器人 Webhook `access_token`（`ci/ding_ci_alert.sh`）
- OpenVPN 服务器公网 IP（`openvpn_client_mgt.sh`）及 `网络拓扑.jpg` 中的公网 IP

---

## 历史资料已知踩坑提醒（参考时注意避开）

1. **`各服务部署命令.md`**：
   - K3s 命令含 `--write-kubeconfig-mode 666`（全局可写高危权限），且多 Master/Worker 加入命令有 `sh - server` / `sh -s -agent` 拼写笔误；
   - MySQL 标题为 8.0 实际下载 8.4 RPM，文中 `default_authentication_plugin` 在 MySQL 8.4 已移除，且 `root@%` 违背安全基线；
   - Nexus 3.70+ 需 JDK 17（文中安装 JDK 11）；Apollo 存在下载 `configservice` 却解压 `portal` 笔误；GitLab 遗漏 `yum install gitlab-ee`；Redis 存在 `cd redis-5.0.3.tar.gz` 笔误。
2. **备份脚本**：
   - `mysql.backup.sh` 首行 `#/bin/bash` 缺 `!`、命令行 `-p` 会暴露密码、未加 `--single-transaction` 会锁表；
   - `mongo.backup.sh` 第 83 行用反引号包裹 `mongodump` 会尝试将标准输出当命令执行。
3. **OpenVPN 脚本**：
   - 吊销证书时重启服务会导致所有在线人员断线，且明文留存 `password` 与免密 `-auto.ovpn` 存在安全风险（现行已切换为外部公共技能 [ssh-encrypted-access](https://github.com/JiahaoLin2018/agent-skills/tree/main/ops/ssh-encrypted-access)）。
