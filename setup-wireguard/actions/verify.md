# Action: verify — 验证 WireGuard VPN 健康与安全基线

## 步骤

1. 校验 `--env`（`nonprod` | `prod`，默认 `nonprod`）。
2. 远程执行安全与连通检查：
   ```bash
   # 1. 容器运行状态
   docker ps --filter name=tech-wireguard-${ENV} --format "{{.Names}} {{.Status}}"

   # 2. 确认 Web UI 仅绑定 127.0.0.1（严禁 0.0.0.0:51821）
   ss -tlnp | grep 51821

   # 3. 确认 WireGuard UDP 端口与接口就绪
   docker exec tech-wireguard-${ENV} wg show

   # 4. 确认内核 IP 转发已开启
   docker exec tech-wireguard-${ENV} sysctl net.ipv4.ip_forward
   ```

## 预期标准

- [ ] `tech-wireguard-${ENV}` 状态为 `Up`
- [ ] `51821` 仅监听在 `127.0.0.1:51821`
- [ ] `wg show` 输出 `interface: wg0` 且端口与 `.env` 中 `WG_PORT` 一致
- [ ] `net.ipv4.ip_forward = 1`
