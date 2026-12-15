# 自建 Docker 数据库备份脚本（MySQL / MongoDB）

## 适用范围（重要）

| 部署形态 | 是否需要本脚本 | 说明 |
|---------|---------------|------|
| **测试机房自建 Docker MySQL / MongoDB**（dev/sit/fat/uat） | **需要** | 防止误删库或宿主机故障丢失测试数据 |
| **自建 ECS / 物理机 Docker 生产 MySQL / MongoDB** | **需要** | 配合异地/OSS 同步满足生产容灾要求 |
| **阿里云托管 RDS MySQL / 云数据库 MongoDB / Tair** | **不需要** | 阿里云自带自动快照、Binlog 任意时间点恢复（PITR）和跨可用区容灾，直接在云控制台配置备份策略即可 |

---

## 脚本清单

| 文件 | 用途 | 关键特性 |
|------|------|---------|
| `mysql-backup.sh` | Docker MySQL 逻辑热备 | `--single-transaction --quick` 不锁表；`MYSQL_PWD` 环境变量防命令行泄露密码；`gzip -t` + `sha256sum` 校验；成功后才清理过期备份 |
| `mongo-backup.sh` | Docker MongoDB 流式归档备份 | `mongodump --archive --gzip` 直接流向宿主机，不占容器磁盘；`MONGO_PWD` 防密码泄露；`gzip -t` + `sha256sum` 校验 |
| `.env.example` | 备份配置模板 | 无明文凭据，部署后需 `chmod 600` |

---

## 快速部署（以测试机房 MySQL 为例）

```bash
# 1. 创建目录并复制脚本与配置
mkdir -p /opt/tech-stack/backup /data/backups/mysql /var/log/tech-stack-backup
cp mysql-backup.sh mongo-backup.sh /opt/tech-stack/backup/
chmod 700 /opt/tech-stack/backup/*.sh

# 2. 为每个实例创建独立的 env 文件（严格 600 权限）
cp .env.example /opt/tech-stack/backup/mysql-dev.env
chmod 600 /opt/tech-stack/backup/mysql-dev.env
vi /opt/tech-stack/backup/mysql-dev.env   # 填入实际 MYSQL_CONTAINER 和 MYSQL_PASSWORD

# 3. 手动演练一次
/opt/tech-stack/backup/mysql-backup.sh /opt/tech-stack/backup/mysql-dev.env

# 4. 配置定时任务（crontab -e，每天凌晨 03:00 执行）
0 3 * * * /opt/tech-stack/backup/mysql-backup.sh /opt/tech-stack/backup/mysql-dev.env >> /var/log/tech-stack-backup/mysql-dev.log 2>&1
30 3 * * * /opt/tech-stack/backup/mongo-backup.sh /opt/tech-stack/backup/mongo-dev.env >> /var/log/tech-stack-backup/mongo-dev.log 2>&1
```

---

## 恢复验证命令（定期抽查）

```bash
# MySQL 恢复（示例：恢复到临时测试容器）
sha256sum -c /data/backups/mysql/tech-mysql-dev/tech-mysql-dev_YYYYMMDD_HHMMSS.sql.gz.sha256
gunzip -c /data/backups/mysql/tech-mysql-dev/tech-mysql-dev_YYYYMMDD_HHMMSS.sql.gz | \
  docker exec -i -e MYSQL_PWD="<PASSWORD>" tech-mysql-dev mysql -u root

# MongoDB 恢复（示例：恢复到临时测试容器）
sha256sum -c /data/backups/mongodb/tech-mongodb-dev/tech-mongodb-dev_YYYYMMDD_HHMMSS.archive.gz.sha256
docker exec -i -e MONGO_PWD="<PASSWORD>" tech-mongodb-dev \
  sh -c 'exec mongorestore --authenticationDatabase=admin --username=admin --password="$MONGO_PWD" --archive --gzip --drop' \
  < /data/backups/mongodb/tech-mongodb-dev/tech-mongodb-dev_YYYYMMDD_HHMMSS.archive.gz
```
