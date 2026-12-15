#!/usr/bin/env bash
#===============================================================================
# 自建 Docker MySQL 在线热备份脚本（仅用于测试机房 / 自建 ECS Docker MySQL）
# 注意：阿里云 RDS MySQL 自带云厂商自动快照与时间点恢复，无需使用本脚本。
#
# 安全与可靠性设计：
#   - set -euo pipefail + umask 077（备份文件仅属主可读）
#   - 密码通过容器内环境变量 MYSQL_PWD 传入，不暴露在宿主机命令行参数中
#   - InnoDB 在线热备（--single-transaction --quick），不锁业务表
#   - 备份写入临时文件 → gzip 完整性校验 → 原子重命名 → 生成 sha256 → 再清理旧备份
#===============================================================================

set -euo pipefail
umask 077

# 加载可选环境变量文件（支持传参指定，如 ./mysql-backup.sh /opt/tech-stack/backup/mysql-dev.env）
ENV_FILE="${1:-${MYSQL_BACKUP_ENV:-/opt/tech-stack/backup/mysql-backup.env}}"
if [ -f "${ENV_FILE}" ]; then
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
fi

# ===== 可配置参数 =====
MYSQL_CONTAINER="${MYSQL_CONTAINER:-tech-mysql-dev}"
MYSQL_USER="${MYSQL_USER:-root}"
MYSQL_PASSWORD="${MYSQL_PASSWORD:-}"
BACKUP_DIR="${BACKUP_DIR:-/data/backups/mysql/${MYSQL_CONTAINER}}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
DATABASES="${DATABASES:-}"              # 为空则备份全部库；多库用空格分隔，如 "app_db order_db"
DINGTALK_WEBHOOK="${DINGTALK_WEBHOOK:-}"

TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
BACKUP_FILE="${BACKUP_DIR}/${MYSQL_CONTAINER}_${TIMESTAMP}.sql.gz"
TMP_FILE="${BACKUP_FILE}.tmp"

# ===== 失败告警 =====
notify_failure() {
    local msg="$1"
    echo "[ERROR] ${msg}" >&2
    rm -f "${TMP_FILE}"
    if [ -n "${DINGTALK_WEBHOOK}" ]; then
        curl -sS -m 5 -H 'Content-Type: application/json' \
            -d "{\"msgtype\":\"text\",\"text\":{\"content\":\"[MySQL备份失败] 主机: $(hostname) 容器: ${MYSQL_CONTAINER} 原因: ${msg}\"}}" \
            "${DINGTALK_WEBHOOK}" >/dev/null 2>&1 || true
    fi
}
trap 'notify_failure "脚本在第 ${LINENO} 行异常退出"' ERR

# ===== 前置校验 =====
if [ -z "${MYSQL_PASSWORD}" ] || [[ "${MYSQL_PASSWORD}" == CHANGE_ME_* ]]; then
    echo "[ERROR] MYSQL_PASSWORD 未配置或仍为 CHANGE_ME_ 占位符" >&2
    exit 1
fi

if ! docker inspect -f '{{.State.Running}}' "${MYSQL_CONTAINER}" 2>/dev/null | grep -qx "true"; then
    echo "[ERROR] 容器未运行: ${MYSQL_CONTAINER}" >&2
    exit 1
fi

mkdir -p "${BACKUP_DIR}"

# ===== 执行逻辑热备 =====
DUMP_ARGS=(
    --single-transaction
    --quick
    --routines
    --triggers
    --events
    --hex-blob
    --default-character-set=utf8mb4
    --set-gtid-purged=OFF
    -u "${MYSQL_USER}"
)

if [ -n "${DATABASES}" ]; then
    # shellcheck disable=SC2206
    DB_LIST=(${DATABASES})
    DUMP_ARGS+=(--databases "${DB_LIST[@]}")
else
    DUMP_ARGS+=(--all-databases)
fi

echo "[INFO] $(date '+%F %T') 开始备份 MySQL 容器 ${MYSQL_CONTAINER} → ${BACKUP_FILE}"
docker exec -e "MYSQL_PWD=${MYSQL_PASSWORD}" "${MYSQL_CONTAINER}" \
    mysqldump "${DUMP_ARGS[@]}" | gzip -c > "${TMP_FILE}"

# ===== 完整性校验 =====
if [ ! -s "${TMP_FILE}" ]; then
    echo "[ERROR] 备份文件为空: ${TMP_FILE}" >&2
    exit 1
fi
gzip -t "${TMP_FILE}"

mv "${TMP_FILE}" "${BACKUP_FILE}"
sha256sum "${BACKUP_FILE}" > "${BACKUP_FILE}.sha256"

# ===== 备份成功后清理过期文件 =====
find "${BACKUP_DIR}" -maxdepth 1 -type f \( -name "${MYSQL_CONTAINER}_*.sql.gz" -o -name "${MYSQL_CONTAINER}_*.sql.gz.sha256" \) \
    -mtime +"${RETENTION_DAYS}" -delete

BACKUP_SIZE="$(du -h "${BACKUP_FILE}" | awk '{print $1}')"
echo "[INFO] $(date '+%F %T') 备份完成: ${BACKUP_FILE} (${BACKUP_SIZE})，已清理超过 ${RETENTION_DAYS} 天的历史备份"
