#!/system/bin/sh
# 缓存与空目录清理— 开机启动 crond
# 作者：Delete&

REAL_MODULE="Printx_Rubbish"

# 模块根：允许外部通过 PX_MODULE_PATH 指定（测试/沙箱用），正常开机为空
MODULE_PATH="${PX_MODULE_PATH:-}"
if [ -z "$MODULE_PATH" ]; then
    for base in /data/adb/modules /data/adb/ksu/modules /data/adb/ap/modules; do
        if [ -d "$base/$REAL_MODULE" ]; then
            MODULE_PATH="$base/$REAL_MODULE"
            break
        fi
    done
fi
[ -z "$MODULE_PATH" ] && MODULE_PATH="/data/adb/modules/$REAL_MODULE"

while [ "$(getprop sys.boot_completed)" != "1" ]; do
    sleep 3
done
sleep 5

# 配置目录与运行时目录必须在这里就定下来：下面 crond 段和监听段都要用
CONF_DIR="${PX_CONF_DIR:-/data/media/0/Android/PrintX/清理垃圾}"
CONF_file="$CONF_DIR/配置文件.conf"
if [ -n "${PX_RUN_DIR:-}" ]; then
    RUN_DIR="$PX_RUN_DIR"
elif [ -n "${PX_CONF_DIR:-}" ]; then
    RUN_DIR="$CONF_DIR/run"
else
    RUN_DIR="/data/adb/PrintX/run"
fi
mkdir -p "$RUN_DIR" 2>/dev/null
chmod 700 "$RUN_DIR" 2>/dev/null

# 单实例：两个 service.sh 并发跑会互相踩——一个正在清 repo_key.lock、另一个刚建好锁，
# 结果锁被删掉（真机 14:25:38 出现过 reacquire）；两个还会各起一个 crond 和一份监听。
# 用 mkdir 原子锁把整段串行化，后来者等前面那个跑完（正常 3~5 秒）。（v1.3.13）
SVC_LOCK="$RUN_DIR/service.lock"
SVC_OWNER=0
release_svc_lock() { [ "$SVC_OWNER" = "1" ] && rm -rf "$SVC_LOCK" 2>/dev/null; }
trap release_svc_lock EXIT
_i=0
while [ "$_i" -lt 20 ]; do
    if mkdir "$SVC_LOCK" 2>/dev/null; then
        echo $$ > "$SVC_LOCK/pid" 2>/dev/null
        SVC_OWNER=1
        break
    fi
    _h=$(cat "$SVC_LOCK/pid" 2>/dev/null)
    if [ -n "$_h" ] && [ -d "/proc/$_h" ] && tr "\0" " " < "/proc/$_h/cmdline" 2>/dev/null | grep -q "service.sh"; then
        sleep 1
        _i=$((_i + 1))
        continue
    fi
    # 持有者已死（被 kill -9 或换版本）：接管
    rm -rf "$SVC_LOCK" 2>/dev/null
    _i=$((_i + 1))
done
# 找可用的 crond：只接受绝对路径且可执行的真二进制
# 开机环境 PATH 里可能有裸名 crond（command -v 只返回 "crond"），它在 nohup 下不可执行，
# 起不来 → 定时清理静默失效。裸名一律判无效，回退到 busybox。（v1.3.31）
# 解析放在锁判断之前：抢不到锁的兜底分支也要用它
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
if [ -z "$CROND_BIN" ]; then
    mp="$(magisk --path 2>/dev/null)"
    if [ -n "$mp" ] && [ -x "$mp/.magisk/busybox/busybox" ]; then
        CROND_BIN="$mp/.magisk/busybox/busybox"
        CROND_APPLET="crond"
    fi
fi

# 写 crond 异常日志，同时做 64KB 轮转（原实现只追加，长期会无限增长）
miss_log() {
    _f="$MODULE_PATH/crond-miss.log"
    if [ -f "$_f" ]; then
        _sz=$(wc -c < "$_f" 2>/dev/null)
        [ -n "$_sz" ] && [ "$_sz" -ge 65536 ] && mv -f "$_f" "$_f.1" 2>/dev/null
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$_f" 2>/dev/null
}

# 起 crond（幂等：已有本模块 crond 就不动）
start_crond() {
    if [ -z "$CROND_BIN" ]; then
        miss_log "未找到可用 crond，定时清理未启动"
        return 1
    fi
    ps -A -o args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | grep -q . && return 0
    if [ -n "$CROND_APPLET" ]; then
        nohup "$CROND_BIN" "$CROND_APPLET" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
    else
        nohup "$CROND_BIN" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
    fi
    # 回验：起完最多等 3 秒确认进程真在，不在就记一条（v1.3.30）
    # 之前只看 ps 不校验结果，crond 实际没起来也要等到下一个整点才发现
    _cn=0
    while [ "$_cn" -lt 3 ]; do
        sleep 1
        _cn=$((_cn + 1))
        ps -A -o args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | grep -q . && return 0
    done
    miss_log "crond 启动后仍未出现（BIN=$CROND_BIN APPLET=$CROND_APPLET）"
    return 1
}

# 起 crond 存活看护（幂等：pid 文件指向的看护还活着就不重复起）
# crond 偶发退出后不会自恢复，定时清理会静默失效，每 60 秒确认一次。
# 只在真机模式启动：沙箱测试传了 PX_MODULE_PATH，不起看护，避免污染用例计数。
# v1.3.30：看护改由独立脚本 crond_watch.sh 承担，PID 由它自己 echo $$ 写入。
# 原来在这里 `crond_watch &` + `echo $!`，冷启动时 $! 会写成本脚本自己的 PID，
# 于是 `/proc/<自己>` 永远存在 → 判定看护已在跑 → 再也不启动，crond 缺失无人拉起。
start_watch() {
    [ -n "$CROND_BIN" ] || return 0
    [ -z "${PX_MODULE_PATH:-}" ] || return 0
    _wp=$(cat "$RUN_DIR/crond_watch.pid" 2>/dev/null)
    if [ -n "$_wp" ] && [ -d "/proc/$_wp" ] && [ "$_wp" != "$$" ] && [ "$_wp" != "$PPID" ]; then
        # 光有进程号不够：历史版本可能把无关进程的号写进来，必须确认 cmdline 是看护
        if tr '\0' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q "crond_watch"; then
            return 0
        fi
    fi
    rm -f "$RUN_DIR/crond_watch.pid" 2>/dev/null
    if [ -f "$MODULE_PATH/crond_watch.sh" ]; then
        MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
            nohup sh "$MODULE_PATH/crond_watch.sh" >/dev/null 2>&1 &
    else
        miss_log "缺少 crond_watch.sh，看护未启动"
    fi
}

# 抢不到 service.lock 时不能整体退出：持锁者可能卡住或正在换版本，
# 直接 exit 会让 crond 与看护长期缺失、定时清理静默失效（v1.3.18）。
# 这里只做幂等兜底：缺 crond 补 crond、缺看护补看护，不碰监听与共享文件。
if [ "$SVC_OWNER" != "1" ]; then
    start_crond
    start_watch
    exit 0
fi

mkdir -p "$MODULE_PATH/cron.d"
# cron 表达式必须按真实模块根和配置生成：路径写死 /data/adb/modules 时，
# KernelSU/APatch 上定时任务会静默失效（v1.3.23）
PX_SCHED=hourly
if [ -f "$CONF_file" ]; then
    . "$CONF_file" 2>/dev/null
    PX_SCHED=${PrintX_Schedule:-hourly}
fi
case "$PX_SCHED" in
    6h) CRON_SPEC="0 */6 * * *" ;;
    daily) CRON_SPEC="0 4 * * *" ;;
    *) CRON_SPEC="0 * * * *" ;;
esac
echo "$CRON_SPEC /system/bin/sh $MODULE_PATH/PrintX.sh" > "$MODULE_PATH/cron.d/root"
chmod 755 "$MODULE_PATH/PrintX.sh" "$MODULE_PATH/service.sh" 2>/dev/null

# 停掉本模块旧的 crond（停完等一下再起，避免 ps 还看得到旧进程导致 start_crond 跳过）
for pid in $(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}'); do
    kill "$pid" 2>/dev/null
done
sleep 1

start_crond
start_watch

# idmap 守卫：/data/resource-cache 被清空会让 zygote SIGABRT、所有新应用起不来。
# 后台跑，幂等，数量正常时只做一次计数就退出，不拖慢开机。
([ -f "$MODULE_PATH/idmap_guard.sh" ] && sh "$MODULE_PATH/idmap_guard.sh" --quiet >/dev/null 2>&1 &)

# 音量上键跳转作者仓库（可在配置里关闭）
REPO_ENABLED=true
if [ -f "$CONF_file" ]; then
    . "$CONF_file"
    REPO_ENABLED=${PrintX_RepoKey:-true}
fi

# 先停掉旧的监听进程：kill -9 + 最多 3 轮确认
# （旧版本没有 trap，TERM 杀不掉读设备子进程；只发 TERM 还会留下孤儿）
for round in 1 2 3; do
    pids=$(ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/repo-key.sh" | grep -v grep | awk '{print $1}')
    [ -z "$pids" ] && break
    for pid in $pids; do
        for c in $(ps -A -o pid,ppid 2>/dev/null | awk -v pp="$pid" '$2==pp {print $1}'); do
            kill -9 "$c" 2>/dev/null
        done
        kill -9 "$pid" 2>/dev/null
    done
    sleep 1
done

# 清掉孤儿读设备进程：按可识别标记匹配（reader 读的是 $RUN_DIR/ev_* 符号链接）。
# 旧写法按 "裸 getevent / timeout 15 getevent" 全局匹配，会误杀别的模块被 init 收养的
# 同类读设备进程；改成路径标记后既精确、又能抓到 timeout 包装被杀后剩下的裸 getevent（v1.3.18）
for pid in $(ps -A -o pid,ppid,args 2>/dev/null | awk -v tag="$RUN_DIR/ev_" \
    '$2==1 && /getevent/ && index($0, tag) > 0 {print $1}'); do
    for c in $(ps -A -o pid,ppid 2>/dev/null | awk -v pp="$pid" '$2==pp {print $1}'); do
        kill -9 "$c" 2>/dev/null
    done
    kill -9 "$pid" 2>/dev/null
done

rm -rf "$RUN_DIR/repo_key.lock" 2>/dev/null
rm -f "$RUN_DIR/repo_key.pid" "$RUN_DIR/repo_key_gv.pid" "$RUN_DIR/repo_key.fifo" 2>/dev/null
# 早期版本把运行时文件放在 sdcard 配置目录，升级后清掉残留
rm -rf "$CONF_DIR/.repo_key.lock" 2>/dev/null
rm -f "$CONF_DIR/.repo_key.pid" "$CONF_DIR/.repo_key_gv.pid" "$CONF_DIR/.repo_key.fifo" "$CONF_DIR/.repo_key_lastup" "$CONF_DIR/.repo_key_lock.log" 2>/dev/null

if [ "$REPO_ENABLED" = "true" ] && [ -f "$MODULE_PATH/repo-key.sh" ]; then
    chmod 755 "$MODULE_PATH/repo-key.sh" 2>/dev/null
    PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" PX_RUN_DIR="$RUN_DIR" \
        nohup sh "$MODULE_PATH/repo-key.sh" >/dev/null 2>&1 &
fi

exit 0
