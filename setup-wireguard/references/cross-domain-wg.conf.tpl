# 跨界节点专用生产 WireGuard 客户端配置模板（wg-quick）
# 适用节点：
#   1. 测试机房 gitlab-runner (prod)  — 固定分配 10.31.0.5/32
#   2. 测试机房 Apollo Portal 宿主机  — 固定分配 10.31.0.6/32
#
# 放置路径（目标机房宿主机）：/etc/wireguard/wg-prod.conf（权限 600）
# 启动命令：systemctl enable --now wg-quick@wg-prod
#
# 关键安全与稳定性要点：
#   1. 禁止设置 DNS = ...，避免覆盖测试机房 dnsmasq，导致无法解析 gitlab.renew.com / nexus.renew.com
#   2. AllowedIPs 仅放行生产 VPC 目标 IP（最小路由面），不劫持任何机房或公网流量
#   3. 开启 PersistentKeepalive = 25，穿透机房 NAT 保持长连接不掉线

[Interface]
PrivateKey = CHANGE_ME_CLIENT_PRIVATE_KEY
# runner-prod 使用 10.31.0.5/32；Apollo Portal 使用 10.31.0.6/32
Address = 10.31.0.5/32
MTU = 1420
# 切勿配置 DNS 行！保留宿主机原有测试机房 dnsmasq 配置

[Peer]
PublicKey = CHANGE_ME_PROD_WG_SERVER_PUBLIC_KEY
PresharedKey = CHANGE_ME_PRESHARED_KEY
Endpoint = CHANGE_ME_PROD_WG_PUBLIC_IP:58219
# 最小路由白名单示例：
#   - runner-prod:   仅填写 <K3S_PROD_VPC_IP>/32, <APOLLO_PROD_VPC_IP>/32
#   - Apollo Portal: 仅填写 <APOLLO_PROD_VPC_IP>/32
AllowedIPs = CHANGE_ME_K3S_PROD_VPC_IP/32, CHANGE_ME_APOLLO_PROD_VPC_IP/32
PersistentKeepalive = 25
