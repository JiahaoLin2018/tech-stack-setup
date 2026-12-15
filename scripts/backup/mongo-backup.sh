#!/usr/bin/env bash
#===============================================================================
# 自建 Docker MongoDB 在线备份脚本（仅用于测试机房 / 自建 ECS Docker MongoDB）
# 注意：阿里云云数据库 MongoDB 自带云厂商自动快照与时间点恢复，无需使用本脚本。
#
# 安全与可靠性设计：
#   - set -euo pipefail + umask 077（备份文件仅属主可读）
#   - 采用 mongodump --archive --gzip 流式输出至宿主机，不在容器内产生临时大文件
#   - 备份写入临时文件 → gzip 完整性校验 → 原子重命名 → 生成 sha256 → 再清理旧备份
#===============================================================================

set -euo pipefail
umask 077

# 加载可选环境变量文件（支持传参指定，如 ./mongo-backup.sh /opt/tech-stack/backup/mongo-dev.env）
ENV_FILE="${1:-${MONGO_BACKUP_ENV:-/opt/tech-stack/backup/mongo-backup.env}}"
if [ -f "${ENV_FILE}" ]; then
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
fi

# ===== 可配置参数 =====
MONGO_CONTAINER="${MONGO_CONTAINER:-tech-mongodb-dev}"
MONGO_USER="${MONGO_USER:-admin}"
MONGO_PASSWORD="${MONGO_PASSWORD:-}"
MONGO_AUTH_DB="${MONGO_AUTH_DB:-admin}"
MONGO_DB="${MONGO_DB:-}"                # 为空则备份全部库；指定库名则仅备份该库
BACKUP_DIR="${BACKUP_DIR:-/data/backups/mongodb/${MONGO_CONTAINER}}"
RETENTION_DAYS="${RETENTION_DAYS:-14}"
DINGTALK_WEBHOOK="${DINGTALK_WEBHOOK:-}"

TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
BACKUP_FILE="${BACKUP_DIR}/${MONGO_CONTAINER}_${TIMESTAMP}.archive.gz"
TMP_FILE="${BACKUP_FILE}.tmp"

# ===== 失败告警 =====
notify_failure() {
    local msg="$1"
    echo "[ERROR] ${msg}" >&2
    rm -f "${TMP_FILE}"
    if [ -n "${DINGTALK_WEBHOOK}" ]; then
        curl -sS -m 5 -H 'Content-Type: application/json' \
            -d "{\"msgtype\":\"text\",\"text\":{\"content\":\"[MongoDB备份失败] 主机: $(hostname) 容器: ${MONGO_CONTAINER} 原因: ${msg}\"}}" \
            "${DINGTALK_WEBHOOK}" >/dev/null 2>&1 || true
    fi
}
trap 'notify_failure "脚本在第 ${LINENO} 行异常退出"' ERR

# ===== 前置校验 =====
if [ -z "${MONGO_PASSWORD}" ] || [[ "${MONGO_PASSWORD}" == CHANGE_ME_* ]]; then
    echo "[ERROR] MONGO_PASSWORD 未配置或仍为 CHANGE_ME_ 占位符" >&2
    exit 1
fi

if ! docker inspect -f '{{.State.Running}}' "${MONGO_CONTAINER}" 2>/dev/null | grep -qx "true"; then
    echo "[ERROR] 容器未运行: ${MONGO_CONTAINER}" >&2
    exit 1
fi

mkdir -p "${BACKUP_DIR}"

# ===== 执行流式归档备份 =====
DUMP_ARGS=(
    --authenticationDatabase="${MONGO_AUTH_DB}"
    --username="${MONGO_USER}"
    --archive
    --gzip
)
if [ -n "${MONGO_DB}" ]; then
    DUMP_ARGS+=(--db="${MONGO_DB}")
fi

echo "[INFO] $(date '+%F %T') 开始备份 MongoDB 容器 ${MONGO_CONTAINER} → ${BACKUP_FILE}"
# 通过容器内环境变量传入密码，避免宿主机命令行泄露明文密码
docker exec -e "MONGO_PWD=${MONGO_PASSWORD}" "${MONGO_CONTAINER}" \
    sh -c 'exec mongodump --password="$MONGO_PWD" "$@"' -- "${DUMP_ARGS[@]}" > "${TMP_FILE}"

# ===== 完整性校验 =====
if [ ! -s "${TMP_FILE}" ]; then
    echo "[ERROR] 备份文件为空: ${TMP_FILE}" >&2
    exit 1
fi
gzip -t "${TMP_FILE}"

mv "${TMP_FILE}" "${BACKUP_FILE}"
sha256sum "${BACKUP_FILE}" > "${BACKUP_FILE}.sha256"

# ===== 备份成功后清理过期文件 =====
find "${BACKUP_DIR}" -maxdepth 1 -type f \( -name "${MONGO_CONTAINER}_*.archive.gz" -o -name "${MONGO_CONTAINER}_*.archive.gz.sha256" \) \
    -mtime +"${RETENTION_DAYS}" -delete

BACKUP_SIZE="$(du -h "${BACKUP_FILE}" | awk '{print $1}')"
echo "[INFO] $(date '+%F %T') 备份完成: ${BACKUP_FILE} (${BACKUP_SIZE})，已清理超过 ${RETENTION_DAYS} 天的历史备份"
