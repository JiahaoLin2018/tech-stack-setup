# Action: start — 部署并启动 WireGuard VPN

按 B 类契约部署测试机房（`nonprod`）或阿里云生产 VPC（`prod`）独立 WireGuard 实例。

## 步骤

### Step 0：--env 参数校验（B 类契约）

- 未传入 `--env` → 默认 `nonprod`
- 允许值：`nonprod` | `prod`；其余值报错退出：`[ERROR] --env 必须为 nonprod 或 prod`
- 确定部署目录：`/opt/tech-stack/wireguard-${ENV}/`
- 确定容器名：`tech-wireguard-${ENV}`

### Step 1：检查 `.env` 与必填配置

从 `<skill_dir>/references/.env` 读取配置并校验无 `CHANGE_ME_*` 残留：
- `WG_ENV`（必须与 `--env` 一致）
- `WG_HOST`（公网固定 IP 或域名）
- `WG_PORT`（生产建议高位非标 UDP 端口，如 `58219`）
- `WG_PASSWORD_HASH`（由 `docker run --rm ghcr.io/wg-easy/wg-easy:14 wgpw '<密码>'` 生成，`.env` 中 `$` 须双写为 `$$`）
- `WG_DEFAULT_ADDRESS` / `WG_SUBNET`：`nonprod` 用 `10.21.0.x` / `10.21.0.0/24`；`prod` 用 `10.31.0.x` / `10.31.0.0/24`
- `WG_DEFAULT_DNS`：`nonprod` 填机房 `dnsmasq` IP；`prod` 填 `100.100.2.136`
- `WG_ALLOWED_IPS`：`prod` 必须包含 `10.31.0.0/24,<生产VPC网段>,100.100.2.136/32`

### Step 2：检查目标主机内核与端口

通过 paramiko 检查：
1. Docker & Docker Compose Plugin 可用；
2. 宿主机内核支持 WireGuard（Linux 5.6+ 内置：`modprobe wireguard` 或 `/sys/module/wireguard`）；
3. `${WG_PORT}/udp` 与 `127.0.0.1:${WG_UI_PORT}` 未被占用。

### Step 3：上传文件并启动容器

1. 创建远程目录 `/opt/tech-stack/wireguard-${ENV}/data`；
2. 通过 `paramiko.SFTPClient.put()` 上传：
   - `references/docker-compose.yml` → `/opt/tech-stack/wireguard-${ENV}/docker-compose.yml`
   - `references/.env` → `/opt/tech-stack/wireguard-${ENV}/.env`（权限 `600`）
3. 远程执行：
   ```bash
   cd /opt/tech-stack/wireguard-${ENV} && docker compose up -d
   ```

### Step 4：通过 SSH 隧道初始化客户端配置（此时勿删公网 22 端口！）

1. 在本地终端建立临时隧道访问管理台（仅本机监听）：
   ```bash
   ssh -N -L 51821:127.0.0.1:51821 root@${HOST}
   ```
2. 浏览器访问 `http://127.0.0.1:51821`，创建运维/研发客户端配置并下载 `.conf` 或扫码导入。
3. 若为 `prod` 实例，按需为测试机房跨界节点创建固定 IP 客户端（`runner-prod`: `10.31.0.5`，`apollo-portal`: `10.31.0.6`），参照 `references/cross-domain-wg.conf.tpl` 删除 `DNS =` 行并在生产侧配置最小端口白名单。

### Step 5：全链路验证通过后再封口（仅生产强制）

> **防锁死铁律**：以下 4 项全部验证通过前，**严禁删除阿里云安全组中的公网 `TCP 22` 规则**！

1. 在阿里云安全组入方向放行 `UDP ${WG_PORT}`；
2. 配置 SSH 密钥登录（`/etc/ssh/sshd_config` 设置 `PubkeyAuthentication yes` 与 `PasswordAuthentication no`）并重启 `sshd`；
3. 本地连接 WireGuard 客户端，逐项验证：
   - [ ] `ssh -i ~/.ssh/id_ed25519 root@<ECS_VPC内网IP>` 登录成功（**不要连 `10.31.0.1`**）
   - [ ] `nslookup mysql-prod.renew.com` / `nslookup grafana-prod.renew.com` 解析到生产内网 IP
   - [ ] `kubectl get nodes` 或访问 `http://grafana-prod.renew.com:3000` 正常
   - [ ] 访问公网网站时出口 IP 仍为本地宽带（确认已分流）
4. 全部通过后，在阿里云安全组**删除公网 `TCP 22`**，仅保留 `TCP 80`、`TCP 443`、`UDP ${WG_PORT}`。极端异常时使用阿里云控制台 **VNC / Workbench** 恢复。

## 部署报告输出

部署完成后更新 `<project_root>/env/wireguard.md`（记录部署日期、环境、节点 IP、UDP 端口、网段与 DNS 配置，禁止提交 Git）。
