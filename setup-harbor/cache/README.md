# Harbor 离线安装包缓存目录

Harbor 离线安装包约 **640MB**，超过 GitHub 单文件 100MB 限制，**不纳入 git 仓库**。
`setup-harbor` 部署时按下列规则获取，联网环境下你无需手动管理本目录。

## 自动获取（推荐）

运行 `setup-harbor start` 时，若本目录缺少安装包，会自动从 Harbor 官方下载到这里，并校验完整性：

```
https://github.com/goharbor/harbor/releases/download/v2.12.0/harbor-offline-installer-v2.12.0.tgz
```

## 手工获取（纯离线环境）

操作机无法访问 GitHub 时，在能联网的机器下载后，放到本目录：

```bash
cd setup-harbor/cache
curl -fLO https://github.com/goharbor/harbor/releases/download/v2.12.0/harbor-offline-installer-v2.12.0.tgz
tar tzf harbor-offline-installer-v2.12.0.tgz >/dev/null && echo "完整性 OK"
```

## 版本与校验

| 项 | 值 |
|----|-----|
| 版本 | v2.12.0 |
| 文件名 | `harbor-offline-installer-v2.12.0.tgz` |
| 大小 | 约 640MB |
| 官方 release | https://github.com/goharbor/harbor/releases/tag/v2.12.0 |
| SHA256 | 见官方 release 页面，下载后用 `sha256sum` 核对 |

> 升级 Harbor 版本时，同步修改本说明与 `actions/start.md` 的 `HARBOR_VERSION`、`references/.env.example` 的 `HARBOR_VERSION`。
