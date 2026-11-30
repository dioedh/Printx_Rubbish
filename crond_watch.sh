#!/system/bin/sh
# crond 存活看护（独立进程）
# v1.3.30：原实现在 service.sh 里用 `crond_watch &` + `echo $!` 记 PID，
# 但 Magisk 冷启动的 busybox sh 下 $! 取到的是脚本自身 PID，导致
# 「pid 文件指向的进程存在 → 判定看护已在跑 → 不再启动」，
# 结果 crond 缺失时没有任何人拉起，定时清理静默失效。
# 改为独立脚本：PID 由脚本自己 echo $$ 写入，与父 shell 无关。

MODULE_PATH=${MODULE_PATH:-/data/adb/modules/Printx_Rubbish}
RUN_DIR=${RUN_DIR:-/data/adb/PrintX/run}
mkdir -p "$RUN_DIR" 2>/dev/null

# 解析 crond：只接受绝对路径且可执行的真二进制
# 开机 PATH 里可能有裸名 crond（command -v 只返回 "crond"），nohup 下不可执行，
# 裸名一律判无效，回退 busybox。（v1.3.31，与 service.sh 保持一致）
CROND_BIN=""
CROND_APPLET=""
_cv="$(command -v crond 2>/dev/null)"
case "$_cv" in
    /*)
        if [ -x "$_cv" ]; then
            CROND_BIN="$_cv"
            CROND_APPLET=""
        fi
        ;;
esac
if [ -z "$CROND_BIN" ]; then
    for bb in /data/adb/magisk/busybox /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox; do
        if [ -x "$bb" ]; then
            CROND_BIN="$bb"
            CROND_APPLET="crond"
            break
        fi
    done
fi
[ -z "$CROND_BIN" ] && exit 0

miss_log() {
    _f="$MODULE_PATH/crond-miss.log"
    if [ -f "$_f" ]; then
        _sz=$(wc -c < "$_f" 2>/dev/null)
        [ -n "$_sz" ] && [ "$_sz" -ge 65536 ] && mv -f "$_f" "$_f.1" 2>/dev/null
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$_f" 2>/dev/null
}

echo $$ > "$RUN_DIR/crond_watch.pid" 2>/dev/null

while [ -d "$MODULE_PATH" ]; do
    if ! ps -A -o args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | grep -q . ; then
        if [ -n "$CROND_APPLET" ]; then
            nohup "$CROND_BIN" "$CROND_APPLET" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
        else
            nohup "$CROND_BIN" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
        fi
        miss_log "crond 不在，已由看护重起"
    fi
    sleep 60
done
