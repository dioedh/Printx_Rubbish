#!/system/bin/sh
# 缓存与空目录清理 — 音量键监听
# 作者：Delete&
#
# 手势：
#   音量上键连按两次（2 秒内）→ 打开作者仓库（受 PrintX_RepoKey 开关控制）
#   音量下键连按两次（2 秒内）→ 关闭仓库跳转开关（写回配置，之后音量上键不再跳转）
#
# 开关：配置文件 PrintX_RepoKey（true/false）；地址：PrintX_RepoURL

MODULE_PATH="${PX_MODULE_PATH:-/data/adb/modules/Printx_Rubbish}"
CONF_DIR="${PX_CONF_DIR:-/data/media/0/Android/PrintX/清理垃圾}"
CONF_file="$CONF_DIR/配置文件.conf"
LOG_file="$CONF_DIR/Clear.log"

# 锁/FIFO/pid 这类"运行时文件"不放 sdcard（FUSE 上被 MediaProvider 或清理流程删过，
# 真机上出现过锁目录莫名消失）。默认落到 /data/adb/PrintX/run（ext4，root 独占）；
# 测试/沙箱传了 PX_CONF_DIR 时跟着它走，避免和真机实例抢同一把锁。
if [ -n "${PX_RUN_DIR:-}" ]; then
    RUN_DIR="$PX_RUN_DIR"
elif [ -n "${PX_CONF_DIR:-}" ]; then
    RUN_DIR="$CONF_DIR/run"
else
    RUN_DIR="/data/adb/PrintX/run"
fi
mkdir -p "$RUN_DIR" 2>/dev/null
chmod 700 "$RUN_DIR" 2>/dev/null

LOCK="$RUN_DIR/repo_key.pid"
FIFO="$RUN_DIR/repo_key.fifo"
GV_PID="$RUN_DIR/repo_key_gv.pid"
LASTUP="$RUN_DIR/repo_key_lastup"
LOCK_LOG="$RUN_DIR/repo_key_lock.log"
[ -f "$CONF_file" ] && . "$CONF_file"
RepoURL=${PrintX_RepoURL:-https://github.com/dioedh?tab=repositories}

# 读设备单次存活上限（秒）。与 service.sh 里的清理条件保持一致，靠它把"本模块的孤儿"
# 与其他模块（如 ccb 用 timeout 30）区分开。
# 取 15 秒是有意的：主循环阻塞在 FIFO 的 read 上时轮不到锁自检，锁/FIFO 被外部删掉后
# 唯一的自愈时机就是 reader 到期（read 拿到 EOF，循环重来）。周期越短，无人守护的窗口越小。
# 切换本身已无空窗（CUR_DEV 复用，见下），缩短周期只多几次 fork，代价可忽略。（v1.3.14）
READER_TIMEOUT=15

# 不能再硬编码 event3：重启/热加载后设备编号会变。
# 而且音量上、下键在这台机器上分属不同设备：上键在 pmic_resin(event3)，下键在 gpio-keys(event0)。
# 只扫 KEY_VOLUMEUP 会永远收不到下键事件（下键双击关开关形同不存在）。
# 所以两个键都要扫，并且排除耳机按键/触控/haptics 这类也上报音量键的设备（否则戴耳机会误触发）。
# 每个候选设备都要能阻塞读才收：多设备一起交给 getevent 时只要一个打不开就整体退出。
pick_dev() {
    for d in $(getevent -pl 2>/dev/null | awk '
        /^add device/ {dev=$NF; name=""}
        /^  name:/ {name=$0}
        /KEY_VOLUMEUP|KEY_VOLUMEDOWN/ {
            if (name ~ /Headset|Button Jack|hapic|haptics|touchpanel|Hall|uinput/) next
            print dev
        }
    ' | sort -u); do
        [ -e "$d" ] || continue
        timeout 1 getevent -l "$d" >/dev/null 2>&1
        [ $? = 124 ] && echo "$d"
    done
}

LOCK_DIR="$RUN_DIR/repo_key.lock"
OWNER=0

# 回收孤儿读设备进程：按可识别标记匹配。
# reader 读的是 $RUN_DIR/ev_<name> 符号链接，所以本模块任何 getevent 的 cmdline 里都含这个路径。
# 这样 timeout 包装被杀后留下的裸 getevent 也能抓到，且绝不会碰到别的模块的读设备进程（v1.3.18）。
kill_orphans() {
    for p in $(ps -A -o pid,ppid,args 2>/dev/null | awk -v tag="$RUN_DIR/ev_" \
        '$2==1 && /getevent/ && index($0, tag) > 0 {print $1}'); do
        for c in $(ps -A -o pid,ppid 2>/dev/null | awk -v pp="$p" '$2==pp {print $1}'); do
            kill -9 "$c" 2>/dev/null
        done
        kill -9 "$p" 2>/dev/null
    done
}

stop_reader() {
    [ -f "$GV_PID" ] || return 0
    # GV_PID 可能有多行（一个设备一个 reader）
    while read -r rp; do
        [ -n "$rp" ] || continue
        # 先杀子进程（真正的 getevent），再杀 timeout 包装，避免只死一半
        for c in $(ps -A -o pid,ppid 2>/dev/null | awk -v pp="$rp" '$2==pp {print $1}'); do
            kill -9 "$c" 2>/dev/null
        done
        kill -9 "$rp" 2>/dev/null
    done < "$GV_PID"
    rm -f "$GV_PID" 2>/dev/null
}

# 只有锁属主才清理共享资源：落败实例（同一份配置目录里的第二个启动者）退出时
# 不能删别人的锁、更不能杀掉别人的读设备进程（v1.3.8 的 D1 缺陷）
cleanup() {
    [ "$OWNER" = "1" ] || return 0
    OWNER=0
    stop_reader
    rm -f "$FIFO" 2>/dev/null
    rm -rf "$LOCK_DIR" 2>/dev/null
    # 顺手清掉早期版本留在 sdcard 上的同名文件
    rm -rf "$CONF_DIR/.repo_key.lock" 2>/dev/null
    rm -f "$CONF_DIR/.repo_key.fifo" "$CONF_DIR/.repo_key_gv.pid" "$CONF_DIR/.repo_key.pid" "$CONF_DIR/.repo_key_lastup" "$CONF_DIR/.repo_key_lock.log" 2>/dev/null
    lock_log "release pid=$$"
}

# 注意：sh 的 TERM/INT/HUP 处理函数返回后会继续执行原脚本，只有 EXIT 才会自动退出。
# 所以信号必须自己 exit，否则"被杀"的实例会继续跑，变成第二个监听（v1.3.11 修复）
on_signal() { cleanup; exit 0; }
trap cleanup EXIT
trap on_signal INT TERM HUP

say() { echo "$(date +"%Y-%m-%d %H:%M:%S") $1" >> "$LOG_file" 2>/dev/null; }
lock_log() { echo "$(date +"%Y-%m-%d %H:%M:%S") $1" >> "$LOCK_LOG" 2>/dev/null; }

# 仅 Magisk 前台才响应手势（对齐 ccb-volkey：避免日常调音量时误弹浏览器）
# 测试/沙箱可设 PX_VOLKEY_FORCE=1 绕过前台判定
magisk_fg() {
    [ "${PX_VOLKEY_FORCE:-0}" = "1" ] && return 0
    dumpsys window 2>/dev/null | grep -m1 'mCurrentFocus' | grep -q 'magisk'
}

# 单实例：用 mkdir 做原子锁（先检查后写 pid 的写法有竞态，并发启动会起出两份）
acquire_lock() {
    tries=0
    while [ "$tries" -lt 2 ]; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            echo $$ > "$LOCK_DIR/pid" 2>/dev/null
            echo $$ > "$LOCK_DIR/.keep" 2>/dev/null
            OWNER=1
            trap cleanup EXIT
            trap on_signal INT TERM HUP
            lock_log "acquire pid=$$"
            return 0
        fi
        holder=$(cat "$LOCK_DIR/pid" 2>/dev/null)
        if [ -n "$holder" ] && [ -d "/proc/$holder" ] && tr "\0" " " < "/proc/$holder/cmdline" 2>/dev/null | grep -q "repo-key.sh"; then
            lock_log "refuse pid=$$ holder=$holder"
            return 1
        fi
        # 持有者已死（或换版本后残留）：接管
        lock_log "takeover pid=$$ stale_holder=$holder"
        rm -rf "$LOCK_DIR" 2>/dev/null
        tries=$((tries + 1))
    done
    return 1
}

# 真机上出现过锁目录莫名消失（实例还活着但已无锁 = 单实例保护失效），
# 所以每轮都自检一次：锁不在或 pid 不是自己，就地重建；被人占了才退出。
ensure_lock() {
    if [ -d "$LOCK_DIR" ] && [ "$(cat "$LOCK_DIR/pid" 2>/dev/null)" = "$$" ]; then
        return 0
    fi
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        echo $$ > "$LOCK_DIR/pid" 2>/dev/null
        echo $$ > "$LOCK_DIR/.keep" 2>/dev/null
        lock_log "reacquire pid=$$ (锁曾丢失)"
        return 0
    fi
    holder=$(cat "$LOCK_DIR/pid" 2>/dev/null)
    if [ -n "$holder" ] && [ -d "/proc/$holder" ] && tr "\0" " " < "/proc/$holder/cmdline" 2>/dev/null | grep -q "repo-key.sh"; then
        lock_log "lost-to pid=$holder self=$$"
        return 1
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        echo $$ > "$LOCK_DIR/pid" 2>/dev/null
        echo $$ > "$LOCK_DIR/.keep" 2>/dev/null
        lock_log "reacquire-after-takeover pid=$$"
        return 0
    fi
    return 1
}

# 落败实例：直接退出，不装 trap，不碰任何共享文件
acquire_lock || exit 0
kill_orphans

# 双击判定的时间戳跨 reader 重建、跨进程重启都要保留，落到文件里
lastup=0
lastdn=0
if [ -f "$LASTUP" ]; then
    _lu=$(awk '{print $1}' "$LASTUP" 2>/dev/null)
    _ld=$(awk '{print $2}' "$LASTUP" 2>/dev/null)
    _now=$(date +%s)
    case "$_lu" in ''|*[!0-9]*) _lu=0;; esac
    case "$_ld" in ''|*[!0-9]*) _ld=0;; esac
    [ "$_lu" -gt 0 ] && [ $((_now - _lu)) -le 2 ] && lastup=$_lu
    [ "$_ld" -gt 0 ] && [ $((_now - _ld)) -le 2 ] && lastdn=$_ld
fi
save_ts() { echo "$lastup $lastdn" > "$LASTUP" 2>/dev/null; }

CUR_DEV=""

# 读设备改用 FIFO + 记录 pid：
# 直接 `getevent | while read` 时 getevent 是管道子进程，本脚本一被杀它就变成孤儿并持续读设备；
# 走 FIFO 后能拿到它的 pid，退出/超时时显式收掉。
# 设备探测只在首次或 reader 秒退（设备失效）时做，平时 timeout 到期直接复用同一设备重起，
# 切换空窗从"3 秒"降到毫秒级（v1.3.9 修复 D2）
while :; do
    [ -d "$MODULE_PATH" ] || break
    # 每轮自检锁：锁目录被外部删掉时原地重建，不退出、不断监听（v1.3.10）
    if ! ensure_lock; then
        lock_log "exit(no-lock) pid=$$"
        break
    fi
    if [ -z "$CUR_DEV" ]; then
        # 把真实设备映射成 $RUN_DIR/ev_<name> 符号链接再交给 getevent 读：
        # 这样 reader 的 cmdline 带本模块路径，孤儿清理能精确识别、不误伤别的模块
        CUR_DEV=""
        for _rd in $(pick_dev); do
            _rn=$(basename "$_rd")
            _rl="$RUN_DIR/ev_$_rn"
            ln -sf "$_rd" "$_rl" 2>/dev/null
            [ -e "$_rl" ] && CUR_DEV="$CUR_DEV $_rl"
        done
        CUR_DEV=$(echo $CUR_DEV)
        if [ -z "$CUR_DEV" ]; then
            sleep 10
            continue
        fi
    fi
    rm -f "$FIFO" 2>/dev/null
    if ! mkfifo "$FIFO" 2>/dev/null; then
        sleep 10
        continue
    fi
    chmod 666 "$FIFO" 2>/dev/null
    started=$(date +%s)
    # Android 的 getevent 只接受单个设备（用法为 [device]），多设备会直接报错退出。
    # 所以每个设备各起一个 reader，输出共同写进同一个 FIFO（单行远小于 PIPE_BUF，不会交错）。
    : > "$GV_PID" 2>/dev/null
    for _d in $CUR_DEV; do
        timeout "$READER_TIMEOUT" getevent -l "$_d" >> "$FIFO" 2>/dev/null &
        echo $! >> "$GV_PID"
    done
    while IFS= read -r line; do
        case "$line" in
            *KEY_VOLUMEUP*DOWN*)
                now=$(date +%s)
                # 连按两次（2 秒内）才跳，单按只当普通调音量，避免误触
                if [ "$lastup" != 0 ] && [ $((now - lastup)) -le 2 ]; then
                    lastup=0
                    save_ts
                    ENABLED=true
                    if [ -f "$CONF_file" ]; then
                        . "$CONF_file"
                        ENABLED=${PrintX_RepoKey:-true}
                        URL=${PrintX_RepoURL:-https://github.com/dioedh?tab=repositories}
                    else
                        URL=$RepoURL
                    fi
                    [ "$ENABLED" = "true" ] || continue
                    magisk_fg || continue
                    input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
                    am start --user 0 -a android.intent.action.VIEW -d "$URL" >/dev/null 2>&1
                    say "音量上键连按两次：打开作者仓库"
                    sleep 3
                else
                    lastup=$now
                    save_ts
                fi
                ;;
            *KEY_VOLUMEDOWN*DOWN*)
                now=$(date +%s)
                # 同样要连按两次：单按只是调小音量，不能顺手把开关关掉（v1.3.9 修复 D3）
                if [ "$lastdn" != 0 ] && [ $((now - lastdn)) -le 2 ]; then
                    lastdn=0
                    save_ts
                    ENABLED=true
                    if [ -f "$CONF_file" ]; then
                        . "$CONF_file"
                        ENABLED=${PrintX_RepoKey:-true}
                    fi
                    [ "$ENABLED" = "true" ] || continue
                    magisk_fg || continue
                    PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" sh "$MODULE_PATH/action.sh" off >/dev/null 2>&1
                    say "音量下键连按两次：关闭仓库跳转"
                    sleep 5
                else
                    lastdn=$now
                    save_ts
                fi
                ;;
        esac
    done < "$FIFO"
    # 读设备那侧退出（超时/设备消失/被杀）：收尾后决定是复用设备还是重新探测
    stop_reader
    rm -f "$FIFO" 2>/dev/null
    life=$(( $(date +%s) - started ))
    # 存活太短说明设备失效（而非正常超时），清空后重新探测；否则直接复用，避免 1~2 秒盲区
    [ "$life" -lt 5 ] && CUR_DEV=""
done

cleanup
exit 0
