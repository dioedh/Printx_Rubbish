#!/system/bin/sh
# 卸载时停掉本模块的 crond
# 作者：Delete&

MODULE_PATH="${MODULE_PATH:-/data/adb/modules/Printx_Rubbish}"

# 合并成单一 printx.sh 后，常驻进程是 printx.sh volkey（音量键监听）与
# printx.sh watch（看护）。看护会周期性重拉 crond，必须先杀看护再杀 crond，
# 否则卸载时 crond 会被重新拉起，进程残留到下次重启。
for pat in "$MODULE_PATH/printx.sh watch" "$MODULE_PATH/printx.sh volkey"; do
    for pid in $(ps -A -o pid,args 2>/dev/null | grep "$pat" | grep -v grep | awk '{print $1}'); do
        for c in $(ps -A -o pid,ppid 2>/dev/null | awk -v pp="$pid" '$2==pp {print $1}'); do
            kill -9 "$c" 2>/dev/null
        done
        kill -9 "$pid" 2>/dev/null
    done
done
for pid in $(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}'); do
    kill -9 "$pid" 2>/dev/null
done

# 运行时目录（锁/FIFO/pid）是本模块私有的，可安全删除
rm -rf /data/adb/PrintX/run 2>/dev/null

# 保留配置目录（含用户自定义黑名单与日志），如需彻底清除请手动删除
# /data/media/0/Android/PrintX

exit 0
