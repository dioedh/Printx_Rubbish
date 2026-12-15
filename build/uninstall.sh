#!/system/bin/sh
# 卸载时停掉本模块的全部常驻进程（反向看门狗 / 看护 / 按键监听 / 采样 / crond）
# 作者：Delete&

MODULE_PATH="${MODULE_PATH:-/data/adb/modules/printx_rubbish}"
# 运行期产物目录：骨架 R08 规定只占 /data/adb/<id>/，卸载必须整个清掉。
DATA=/data/adb/printx_rubbish
# v1.8.9 之前用的是固定名 /data/adb/PrintX，升级用户的残留一并带走
DATA_OLD=/data/adb/PrintX

# 收进程前先解冻：SIGSTOP 挂着的应用若没人 CONT，卸载后会一直停到重启
if [ -s "$DATA/guard/state/frozen.list" ] || [ -s "$DATA_OLD/guard/state/frozen.list" ]; then
    sh "$MODULE_PATH/printx.sh" pg_unfreeze >/dev/null 2>&1
fi

# 顺序有讲究：先收反向看门狗（它会重拉看护），再看护（会重拉 crond 与采样），
# 最后收被看护的。倒过来做，卸载脚本自己就会把进程重新拉起来，残留到下次重启。
for pid in $(ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/printx.sh pgwatch" | grep -v grep | awk '{print $1}'); do
    kill -9 "$pid" 2>/dev/null
done
for pid in $(ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/printx.sh watch" | grep -v grep | awk '{print $1}'); do
    kill -9 "$pid" 2>/dev/null
done
for pid in $(ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/printx.sh pg " | grep -v grep | awk '{print $1}'); do
    kill -9 "$pid" 2>/dev/null
done
for pid in $(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}'); do
    kill -9 "$pid" 2>/dev/null
done

# 兜底收子进程：父壳被 -9 之后，它拉起的 sleep / awk 子壳可能还挂在 init 名下。
# 只认同命令行里带本模块脚本的进程，系统里天然的孤儿一个都不碰。
for pid in $(ps -A -o pid,args 2>/dev/null | grep "printx.sh" | grep -v grep | awk '{print $1}'); do
    ppid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [ -n "$ppid" ] && kill -9 "$pid" 2>/dev/null
done

# 运行期目录（锁/FIFO/pid/打点/冻结表）是本模块私有的，整个删掉
rm -rf "$DATA" "$DATA_OLD" 2>/dev/null

# 保留配置目录（含用户自定义黑名单与日志），如需彻底清除请手动删除
# /data/media/0/Android/PrintX

exit 0
