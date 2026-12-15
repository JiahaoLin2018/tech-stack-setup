#!/bin/bash

time_str() {
  echo $(date -d @$1 "+%Y-%m-%d %H:%M:%S")
}

print_duration() {
    local start_time=$1
    local end_time=$2

    # 计算运行时长（以秒为单位）
    local duration=$((end_time - start_time))

    # 将运行时长转换为分钟和秒
    local minutes=$((duration / 60))
    local seconds=$((duration % 60))

    # 输出运行时长
    echo "${minutes} 分 ${seconds} 秒"
}

clean() {
  clean_dir="$1"
  old_file=`ls -rt $clean_dir |head -1`
  file_num=`ls $clean_dir |wc -l`
  if [ "$file_num" -gt 7 ]; then
      old_file_path="$clean_dir/$old_file"
      echo "删除备份文件：${old_file_path}"
      rm -f "$old_file_path"
  fi
}

# 脚本参数
FILE_NAME="mongo-`date "+%Y%m%d"`"
DIR="/root/mongo-backup"
TEMP_DIR="${DIR}/temp"
DATA_DIR="${DIR}/data"
LOG_DIR="${DIR}/logs"

MONGO_URI="mongodb://root:CHANGE_ME_MONGO_ROOT_PASSWORD@CHANGE_ME_MONGO_HOST_1:27017,CHANGE_ME_MONGO_HOST_2:27017/?replicaSet=rs0&serverSelectionTimeoutMS=5000&connectTimeoutMS=10000&authSource=admin&authMechanism=SCRAM-SHA-256"

#MONGO_URI="mongodb://root:CHANGE_ME_FAT_MONGO_PASSWORD@CHANGE_ME_FAT_MONGO_HOST_0:27017,CHANGE_ME_FAT_MONGO_HOST_1:27017/?replicaSet=rs0&serverSelectionTimeoutMS=5000&connectTimeoutMS=10000&authSource=admin&authMechanism=SCRAM-SHA-256"

#MONGO_URI="mongodb://root:CHANGE_ME_FWS_MONGO_PASSWORD@CHANGE_ME_FWS_MONGO_HOST_0:27017,CHANGE_ME_FWS_MONGO_HOST_1:27017/?replicaSet=rs0&serverSelectionTimeoutMS=5000&connectTimeoutMS=10000&authSource=admin&authMechanism=SCRAM-SHA-256"

echo "目标数据库： $MONGO_URI"

# 过滤数据库
DATABASES_ALL=`mongosh $MONGO_URI --quiet --eval 'db.adminCommand("listDatabases").databases.map(d => d.name)'`
echo "查询到的数据库有 $DATABASES_ALL"
# DATABASES_ALL 得到的是 [ 'database1', 'database2', 'database3']，这里去掉方括号和逗号并替换逗号为换行符后再筛选
DATABASES=$(echo "$DATABASES_ALL" | sed "s/^\[ '\(.*\)' \]$/\1/" | tr "', " "\n" | grep -E '^(marco|shanks|simpson|tezzolo|cat|zoro|hawk)')
# 匹配结果转数组
IFS=$'\n' read -r -d '' -a DATABASES_ARRAY <<< "$DATABASES"
echo "需要备份的数据库有 ${DATABASES_ARRAY[@]}"

# 如果没有需要备份的数据库清理备份文件后直接返回
if [ ${#DATABASES_ARRAY[@]} -eq 0 ]; then
    echo "同步数据库为空，清理文件后直接返回"
    start_time=$(date +%s)
    echo "$(time_str $start_time) 开始清理备份文件..."
    clean "$DATA_DIR"
    clean "$LOG_DIR"
    end_time=$(date +%s)
    echo "$(time_str $end_time) 完成备份文件的清理，运行时长：$(print_duration $start_time $end_time)"
    exit 0
fi

# 临时文件夹不存在就新建，存在就清空
if [ -d "$TEMP_DIR" ]; then
  echo "临时文件夹存在，清空临时文件夹..."
  rm -rf "$TEMP_DIR"/*
else
  mkdir -p "$TEMP_DIR"
fi

# mongodump 备份数据
start_total_time=$(date +%s)
echo "$(time_str $start_total_time) 开始数据库备份..."
for database in ${DATABASES_ARRAY[@]}; do
    start_time=$(date +%s)
    echo "$(time_str $start_time) 开始备份数据库: $database..."
    `mongodump --uri=$MONGO_URI -d $database -o $TEMP_DIR`
    end_time=$(date +%s)
    echo "$(time_str $end_time) 完成备份数据库：$database，运行时长：$(print_duration $start_time $end_time)"
done

# 压缩备份数据
start_time=$(date +%s)
echo "$(time_str $start_time) 开始压缩备份文件..."
cd ${TEMP_DIR}
tar -czvf $DATA_DIR/$FILE_NAME.bak.tar.gz *
cd ${DIR}
rm -rf $TEMP_DIR
end_time=$(date +%s)
echo "$(time_str $end_time) 完成压缩备份文件，运行时长：$(print_duration $start_time $end_time)"

# 清理备份文件
start_time=$(date +%s)
echo "$(time_str $start_time) 开始清理备份文件..."
clean "$DATA_DIR"
clean "$LOG_DIR"
end_time=$(date +%s)
echo "$(time_str $end_time) 完成备份文件的清理，运行时长：$(print_duration $start_time $end_time)"
echo '=======================end============================'
end_total_time=$(date +%s)
echo "$(time_str $end_total_time) 运行时长：$(print_duration $start_total_time $end_total_time)"

#解压使用 tar -xzvf filename.tar.gz -C toBakPath
#恢复使用 mongorestore 命令，如：mongorestore --uri="mongodb://xxxxx/db?replicaSet=rs0&connectTimeoutMS=10000&authSource=admin&authMechanism=SCRAM-SHA-1" --dir toBakPath/db --drop --verbose
