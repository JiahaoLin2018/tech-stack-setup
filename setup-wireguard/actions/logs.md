# Action: logs — 查看 WireGuard VPN 日志

## 步骤

1. 校验 `--env`（`nonprod` | `prod`，默认 `nonprod`）。
2. 远程执行：
   ```bash
   docker logs --tail 50 tech-wireguard-${ENV}
   ```
