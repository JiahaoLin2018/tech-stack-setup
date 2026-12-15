# setup-wireguard 运维记录与踩坑速查

## 1. Docker bridge 模式下 `ssh root@10.31.0.1` 报 Connection refused

**现象**：连上生产 WireGuard 后，执行 `ssh root@10.31.0.1` 连接被拒。

**根因**：`wg-easy` 运行在 Docker bridge 网络内，`10.31.0.1` 是容器内部的 `wg0` 网卡地址，容器内并未运行 `sshd`。

**处理**：SSH 必须连接 **ECS 的 VPC 内网 IP**（如 `ssh -i ~/.ssh/id_ed25519 root@10.30.x.x`），并确保该 VPC 网段在 `WG_ALLOWED_IPS` 内。

---

## 2. 连上生产 WireGuard 后解析不了 PrivateZone（`*.renew.com`）与 RDS 内网域名

**现象**：ping 生产内网 IP 正常，但 `nslookup mysql-prod.renew.com` 或 `grafana-prod.renew.com` 解析失败。

**根因**：`wg-easy` 默认 `WG_DEFAULT_DNS` 为 `1.1.1.1`，未指向阿里云 VPC 内置 DNS，或 `WG_ALLOWED_IPS` 未放行 `100.100.2.136/32`。

**处理**：在 `.env` 中显式配置：
```env
WG_DEFAULT_DNS=100.100.2.136
WG_ALLOWED_IPS=10.31.0.0/24,10.30.0.0/16,100.100.2.136/32
```

---

## 3. `runner-prod` / `Apollo Portal` 连生产 WireGuard 后无法解析 `gitlab.renew.com`

**现象**：测试机房的跨界宿主机启了 `wg-quick@wg-prod` 后，构建报 `Could not resolve host: gitlab.renew.com`。

**根因**：客户端配置文件里带了 `DNS = 100.100.2.136`，覆盖了宿主机原本的机房 `dnsmasq`。

**处理**：跨界节点的 `/etc/wireguard/wg-prod.conf` 中**删除 `DNS =` 行**，仅通过机房 `dnsmasq` `hosts.lan` 登记 `apollo-config-prod.renew.com`（指向生产 Apollo VPC 内网 IP），其余机房域名照常走 `dnsmasq`。

---

## 4. Nginx `allow 10.31.0.0/24` 不生效（报 403）

**现象**：在宿主机 Nginx 中对某个域名配了 `allow 10.31.0.0/24; deny all;`，连上 WireGuard 访问仍返回 403。

**根因**：
1. 若域名解析为公网 IP 且公网 IP 不在 `WG_ALLOWED_IPS` 中，请求根本未走 WireGuard；
2. 即使走了 WireGuard，`wg-easy` 容器内默认做了 `MASQUERADE`，宿主机 Nginx 看到的来源 IP 是 Docker 网桥 IP 而非 `10.31.0.x`。

**处理**：内部管理台不要暴露在公网 DNS，直接走 PrivateZone 内网解析 + 生产 WireGuard 内网访问（方案 B）；若公网域名必须做白名单，在 `edge-nginx` 上按来源公网出口 IP 白名单放行。

---

## 5. Docker Compose `.env` 中 bcrypt 哈希 `$` 被变量展开导致登录失败

**现象**：填入 `wgpw` 生成的 `$2a$12$...` 后，管理台密码怎么输都报错。

**根因**：Docker Compose 读取 `.env` 时会将 `$2`、`$12` 识别为环境变量并替换为空。

**处理**：在 `.env` 中把 `WG_PASSWORD_HASH` 里的每个 `$` 双写为 `$$`（如 `$$2a$$12$$...`）。
