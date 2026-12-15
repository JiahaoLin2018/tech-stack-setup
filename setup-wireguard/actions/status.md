# Action: status — 查看 WireGuard VPN 状态

## 步骤

1. 校验 `--env`（`nonprod` | `prod`，默认 `nonprod`）。
2. 远程执行：
   ```bash
   docker ps --filter name=tech-wireguard-${ENV}
   docker exec tech-wireguard-${ENV} wg show
   ```
3. 输出容器状态、监听 UDP 端口、已连接 Peer 数量及最近握手时间。
