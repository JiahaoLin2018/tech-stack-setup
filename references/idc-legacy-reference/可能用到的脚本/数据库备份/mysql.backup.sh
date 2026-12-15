#/bin/bash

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


mysql_name=root
mysql_password=CHANGE_ME_MYSQL_ROOT_PASSWORD
mysql_host=CHANGE_ME_MYSQL_HOST
file_name="ukon-`date "+%Y%m%d"`"

databases=`mysql -u$mysql_name -p$mysql_password -h$mysql_host -e "show databases;" |grep -Ev "Database|information_schema|mysql|sys|performance_schema"` 

start_total_time=$(date +%s)
echo "$(time_str $start_total_time) 开始数据库备份(只备份tezzolo或者是shanks开头的数据库)..."
echo '======================start=========================='
for database in $databases
do
  if [[ $database == tezzolo-* || $database == shanks-* ]]; then
    start_time=$(date +%s)
    echo "$(time_str $start_time) 开始备份数据库: $database..."
    mysqldump -u$mysql_name -p$mysql_password -h$mysql_host $database > $database.sql
    end_time=$(date +%s)
    echo "$(time_str $end_time) 完成备份数据库：$database，运行时长：$(print_duration $start_time $end_time)"
  fi
done


start_time=$(date +%s)
echo "$(time_str $start_time) 开始压缩sql文件..."
tar -czvf /root/mysql-backup/data/$file_name.sql.tar.gz *.sql
rm -f *.sql
end_time=$(date +%s)
echo "$(time_str $end_time) 完成压缩sql文件，运行时长：$(print_duration $start_time $end_time)"

start_time=$(date +%s)
echo "$(time_str $start_time) 开始清理备份文件..."
clean "/root/mysql-backup/data"
clean "/root/mysql-backup/logs"
end_time=$(date +%s)
echo "$(time_str $end_time) 完成备份文件的清理，运行时长：$(print_duration $start_time $end_time)"
echo '=======================end============================'
end_total_time=$(date +%s)
echo "$(time_str $end_total_time) 运行时长：$(print_duration $start_total_time $end_total_time)"
