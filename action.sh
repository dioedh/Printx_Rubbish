#!/system/bin/sh
# 缓存与空目录清理 — Magisk「操作」按钮
# 作者：Delete&
#
# 点「操作」= 显示运行状态；仓库跳转开启时同时打开作者仓库页。
# 也可命令行使用：sh action.sh on|off|toggle|status

MODULE_PATH="${PX_MODULE_PATH:-/data/adb/modules/Printx_Rubbish}"
CONF_DIR="${PX_CONF_DIR:-/data/media/0/Android/PrintX/清理垃圾}"
CONF_file="$CONF_DIR/配置文件.conf"
SUM_file="$CONF_DIR/最近一次.txt"
TRASH="$CONF_DIR/.trash"

[ -f "$CONF_file" ] && . "$CONF_file"
RepoKey=${PrintX_RepoKey:-true}
RepoURL=${PrintX_RepoURL:-https://github.com/dioedh?tab=repositories}

set_repo_key() {
    val="$1"
    if [ ! -f "$CONF_file" ]; then
        echo "配置文件不存在：$CONF_file"
        return 1
    fi
    tmp="$CONF_file.tmp"
    if grep -q '^PrintX_RepoKey=' "$CONF_file"; then
        sed "s#^PrintX_RepoKey=.*#PrintX_RepoKey=$val#" "$CONF_file" > "$tmp"
    else
        cat "$CONF_file" > "$tmp"
        echo "PrintX_RepoKey=$val" >> "$tmp"
    fi
    mv -f "$tmp" "$CONF_file"
    echo "仓库跳转已设为：$val"
}

listener_running() {
    ps -A -o pid,args 2>/dev/null | grep -q "$MODULE_PATH/repo-key.sh"
}

start_listener() {
    [ -f "$MODULE_PATH/repo-key.sh" ] || return 0
    if listener_running; then
        echo "音量键监听：已在运行"
        return 0
    fi
    chmod 755 "$MODULE_PATH/repo-key.sh" 2>/dev/null
    PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" \
        nohup sh "$MODULE_PATH/repo-key.sh" >/dev/null 2>&1 &
    sleep 2
    if listener_running; then echo "音量键监听：已启动（面具界面内：音量上键双击开仓库，音量下键双击关开关）"; else echo "音量键监听：启动失败"; fi
}

show_status() {    echo "=== 缓存与空目录清理 ==="
    if [ -f "$SUM_file" ]; then
        sed -n '1,9p' "$SUM_file"
    else
        echo "暂无运行记录"
    fi
    echo "---"
    if [ -d "$TRASH" ]; then
        sz=$(du -sm "$TRASH" 2>/dev/null | awk '{print $1}')
        n=$(ls "$TRASH" 2>/dev/null | wc -l)
        echo "回收站：${n} 批 / ${sz:-0}MB（保留 ${PrintX_TrashDays:-3} 天，上限 ${PrintX_TrashMaxMB:-2048}MB）"
    else
        echo "回收站：空"
    fi
    if ps -A -o pid,args 2>/dev/null | grep -q "$MODULE_PATH/repo-key.sh"; then
        echo "音量键监听：运行中"
    else
        echo "音量键监听：未运行"
    fi
    memfree=$(awk '/^MemAvailable:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null)
    echo "内存回收：$([ "${PrintX_MemClean:-true}" = "true" ] && echo 开启 || echo 关闭)  当前可用 ${memfree:-?}MB（阈值 ${PrintX_MemGateMB:-1024}MB）"
    echo "日志/取证：$([ "${PrintX_LogClean:-true}" = "true" ] && echo "开启（保留 ${PrintX_LogKeepDays:-3} 天）" || echo 关闭)  系统垃圾：$([ "${PrintX_JunkClean:-true}" = "true" ] && echo "开启（保留 ${PrintX_JunkKeepDays:-7} 天）" || echo 关闭)"
    echo "仓库跳转：$([ "$RepoKey" = "true" ] && echo 开启 || echo 关闭)（面具界面内双击音量+ 打开）  $RepoURL"
}

case "$1" in
    on) set_repo_key true; start_listener; exit 0 ;;
    off) set_repo_key false; exit 0 ;;
    mem) echo "=== 内存回收 ==="; sh "$MODULE_PATH/PrintX.sh" mem; exit 0 ;;
    toggle)
        if [ "$RepoKey" = "true" ]; then set_repo_key false; else set_repo_key true; fi
        exit 0
        ;;
    status) show_status; exit 0 ;;
esac

show_status

if [ "$RepoKey" = "true" ]; then
    start_listener
    input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
    am start --user 0 -a android.intent.action.VIEW -d "$RepoURL" >/dev/null 2>&1 &&
        echo "---" && echo "已打开作者仓库"
else
    echo "---"
    echo "仓库跳转已关闭；开启：sh action.sh on"
fi

exit 0
