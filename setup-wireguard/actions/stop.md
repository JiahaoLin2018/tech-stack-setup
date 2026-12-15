# Action: stop — 停止 WireGuard VPN

## 步骤

1. 校验 `--env`（`nonprod` | `prod`，默认 `nonprod`）。
2. **高风险提示**：若为 `prod` 实例，停止容器将中断所有通过生产 WireGuard 的运维连接与跨界发版通道，执行前必须向用户二次确认。
3. 远程执行：
   ```bash
   cd /opt/tech-stack/wireguard-${ENV} && docker compose down
   ```
4. 数据目录 `/opt/tech-stack/wireguard-${ENV}/data/` 保留不删除。
