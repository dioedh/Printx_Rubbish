#!/system/bin/sh
# 缓存与空目录清理
# 作者：Delete&
#
# 设计原则：
#   1. 默认只清理明确的缓存/日志类路径，绝不触碰应用数据（databases / files / lib / assets / plugins）。
#   2. 目标应用进程存活时跳过该条目（避免删除正在使用的文件导致崩溃）。
#   3. 白名单按前缀匹配（父目录条目可保护其下所有子路径）。
#   4. 核心系统目录硬保护，任何配置都无法越权删除。
#   5. 删除先进回收站，到期或超配额才真删，误删可回滚。
#   6. 可按剩余空间触发：空间充足时跳过目录清理，只做系统级缓存回收。
#   7. 内存回收走真实内核路径（drop_caches 等），不做"先吃满再释放"的表演式清理。
#
# 用法：sh PrintX.sh [dry|trim|mem|report]
#   dry    = 只记录将做什么，不实际删除/移动/回收
#   trim   = 只调用系统缓存回收（pm trim-caches）
#   mem    = 只做内存回收（drop_caches / 可选 am kill-all）
#   report = 输出最近一次摘要

MODULE_PATH="${MODULE_PATH:-/data/adb/modules/Printx_Rubbish}"
CONF_DIR="/data/media/0/Android/PrintX/清理垃圾"
CONF_file="$CONF_DIR/配置文件.conf"
BLACK_file="$CONF_DIR/黑名单.conf"
WHITE_file="$CONF_DIR/白名单.conf"
LOG_file="$CONF_DIR/Clear.log"
TIMES_file="$CONF_DIR/Times"
SUM_file="$CONF_DIR/最近一次.txt"
TRASH="$CONF_DIR/.trash"

mkdir -p "$CONF_DIR" 2>/dev/null

# ---------- 默认配置 ----------
if [ ! -f "$CONF_file" ]; then
cat > "$CONF_file" <<'EOF'
# 缓存与空目录清理配置
# 作者：Delete&
# 以下选项.开启填入：true，关闭填入：false

# 是否启用空文件夹扫描
PrintX_A=true

# 空文件夹扫描目标目录
PrintX_B=/data/media/0

# 是否递归扫描子目录
PrintX_C=false

# 是否启用黑名单清理
PrintX_Blacklist_check=true

# 演练模式：只记日志不删文件
PrintX_DryRun=false

# 目标应用进程存活时跳过该条目
PrintX_SkipRunning=true

# 允许删除应用数据目录（databases/files/lib/assets/plugins）
# 默认关闭，开启后风险自负
PrintX_AllowAppData=false

# 单个日志上限（KB），超出后轮转为 Clear.log.1
PrintX_LogMaxKB=512

# 调用系统缓存回收（pm trim-caches）
PrintX_PmTrim=true

# 系统缓存回收的剩余空间目标（MB）：可用空间低于该值时才触发
PrintX_PmTrimMB=2048

# 内存回收：可用内存低于阈值时，回收内核缓存
# 真实回收，不是"先吃满内存再释放"的表演式清理
PrintX_MemClean=true

# 内存阈值（MB）：可用内存低于该值才触发回收
PrintX_MemGateMB=1024

# 回收内核缓存（sync + /proc/sys/vm/drop_caches）
PrintX_DropCaches=true

# 同时杀掉后台进程（am kill-all）。默认关闭：会无差别清理后台
PrintX_KillBg=false

# 空间阈值（%）：0 表示关闭；设为 80 表示使用率低于 80% 时跳过目录清理
PrintX_SpaceGatePct=0

# 删除先进回收站
PrintX_Trash=true

# 回收站保留天数
PrintX_TrashDays=3

# 回收站占用上限（MB），超出按最旧删除
PrintX_TrashMaxMB=2048

# 每轮生成摘要文件 最近一次.txt
PrintX_Summary=true

# 日志与取证清理：/data/anr、/data/tombstones、/data/system/dropbox、/data/log
# 只清超过保留天数的文件，目录本身不动
PrintX_LogClean=true
PrintX_LogKeepDays=3

# 系统垃圾清理：缩略图、LOST.DIR、.DS_Store/._*/Thumbs.db、/data/app 下孤儿 apk
PrintX_JunkClean=true
PrintX_JunkKeepDays=7

# 音量键跳转作者仓库：音量上键打开，音量下键关闭本开关
PrintX_RepoKey=true

# 跳转地址
PrintX_RepoURL=https://github.com/dioedh?tab=repositories
EOF
fi
[ -f "$CONF_file" ] && . "$CONF_file"

PrintX_A=${PrintX_A:-true}
PrintX_B=${PrintX_B:-/data/media/0}
PrintX_C=${PrintX_C:-false}
PrintX_Blacklist_check=${PrintX_Blacklist_check:-true}
PrintX_DryRun=${PrintX_DryRun:-false}
PrintX_SkipRunning=${PrintX_SkipRunning:-true}
PrintX_AllowAppData=${PrintX_AllowAppData:-false}
PrintX_LogMaxKB=${PrintX_LogMaxKB:-512}
PrintX_PmTrim=${PrintX_PmTrim:-true}
PrintX_PmTrimMB=${PrintX_PmTrimMB:-2048}
PrintX_MemClean=${PrintX_MemClean:-true}
PrintX_MemGateMB=${PrintX_MemGateMB:-1024}
PrintX_DropCaches=${PrintX_DropCaches:-true}
PrintX_KillBg=${PrintX_KillBg:-false}
PrintX_SpaceGatePct=${PrintX_SpaceGatePct:-0}
PrintX_Trash=${PrintX_Trash:-true}
PrintX_TrashDays=${PrintX_TrashDays:-3}
PrintX_TrashMaxMB=${PrintX_TrashMaxMB:-2048}
PrintX_Summary=${PrintX_Summary:-true}

# 取证与日志清理（按保留天数，默认只清 3 天前的，避免把排障证据全删光）
PrintX_LogClean=${PrintX_LogClean:-true}
PrintX_LogKeepDays=${PrintX_LogKeepDays:-3}

# 系统垃圾文件清理（缩略图 / LOST.DIR / .DS_Store / Thumbs.db / /data/app 里的孤儿 apk）
PrintX_JunkClean=${PrintX_JunkClean:-true}
PrintX_JunkKeepDays=${PrintX_JunkKeepDays:-7}

MODE="all"
[ "$1" = "dry" ] && PrintX_DryRun=true
[ "$1" = "trim" ] && MODE="trim"
[ "$1" = "mem" ] && MODE="mem"
[ "$1" = "report" ] && MODE="report"

if [ "$MODE" = "report" ]; then
    if [ -f "$SUM_file" ]; then cat "$SUM_file"; else echo "暂无摘要"; fi
    exit 0
fi

# ---------- 默认黑名单（仅缓存/日志类） ----------
if [ ! -f "$BLACK_file" ]; then
cat > "$BLACK_file" <<'EOF'
# 循环清理黑名单（私有版）
# 只允许填写缓存/日志/临时目录。应用数据目录（databases、files、lib、
# app_assets、plugins）默认会被安全策略拒绝，需开启 PrintX_AllowAppData 才放行。
# 每行一个路径；行首 # 为注释；支持 * 通配。

# 抖音
/data/user/0/com.ss.android.ugc.aweme/cache
/data/media/0/Android/data/com.ss.android.ugc.aweme/cache

# 微信
/data/data/com.tencent.mm/cache/
/data/media/0/Android/data/com.tencent.mm/cache

# QQ
/data/media/0/Android/data/com.tencent.mobileqq/cache

# 哔哩哔哩
/data/data/tv.danmaku.bili/cache

# 通用浏览器/临时目录
/data/media/0/browser/
/data/media/0/Catfish/
/data/media/0/ttscache/

# 系统应用数据外的日志
/data/media/0/*_*_log.txt
EOF
fi

# ---------- 默认白名单 ----------
if [ ! -f "$WHITE_file" ]; then
cat > "$WHITE_file" <<'EOF'
# 白名单（前缀匹配：填写父目录即可保护其下全部子路径）
/data/adb
/data/system
/data/misc
/data/local
/data/property
/data/vendor
/system
/vendor
/product
/odm
/data/media/0/Android/PrintX
/data/media/0/DCIM
/data/media/0/Pictures
/data/media/0/Download
/data/media/0/Documents
/data/media/0/Music
/data/media/0/Movies
EOF
fi

# ---------- 硬保护（任何配置都不能删） ----------
hard_denied() {
    case "$1" in
        ""|"/"|"/data"|"/data/"|"/data/media"|"/data/media/0") return 0 ;;
        # 显式放行的取证/日志目录（只允许删其下的具体文件，目录本身仍受保护）
        "/data/anr/"*|"/data/tombstones/"*|"/data/system/dropbox/"*|"/data/log/"*) return 1 ;;
        /data/adb*|/data/system*|/data/misc*|/data/local*|/data/property*|/data/vendor*|/data/apex*|/data/dalvik-cache*) return 0 ;;
        /system*|/vendor*|/product*|/system_ext*|/odm*|/root*|/proc*|/sys*|/dev*) return 0 ;;
        "$CONF_DIR"*|"$MODULE_PATH"*) return 0 ;;
    esac
    return 1
}

# 路径归属的包名（仅识别应用私有目录/外部数据目录）
pkg_of_path() {
    case "$1" in
        /data/data/*) echo "${1#/data/data/}" | cut -d/ -f1 ;;
        /data/user/0/*) echo "${1#/data/user/0/}" | cut -d/ -f1 ;;
        /data/user/*/*) tmp="${1#/data/user/}"; echo "${tmp#*/}" | cut -d/ -f1 ;;
        /data/media/0/Android/data/*) echo "${1#/data/media/0/Android/data/}" | cut -d/ -f1 ;;
        *) echo "" ;;
    esac
}

# 是否属于"缓存"路径
is_cache_path() {
    case "$1" in
        */cache|*/cache/|*/cache/*|*/cache/*/*) return 0 ;;
        *.cache|*cache|*/Cache|*/Cache/|*/cache2/*) return 0 ;;
    esac
    return 1
}

# 白名单前缀匹配
whitelisted() {
    [ -f "$WHITE_file" ] || return 1
    while IFS= read -r w || [ -n "$w" ]; do
        w="${w%$'\r'}"
        case "$w" in ''|\#*) continue ;; esac
        case "$1" in
            "$w"|"$w"/*) return 0 ;;
        esac
    done < "$WHITE_file"
    return 1
}

rotate_log() {
    [ -f "$LOG_file" ] || return 0
    size=$(wc -c < "$LOG_file" 2>/dev/null)
    [ -n "$size" ] || return 0
    [ "$size" -ge $((PrintX_LogMaxKB * 1024)) ] && mv -f "$LOG_file" "$LOG_file.1" 2>/dev/null
    return 0
}

say() { echo "$(date +"%Y-%m-%d %H:%M:%S") $1" >> "$LOG_file"; }

# ---------- 磁盘状态 ----------
df_avail_kb() { df -k /data 2>/dev/null | awk 'NR==2 {print $4}' | tr -dc '0-9'; }
df_used_pct() { df -k /data 2>/dev/null | awk 'NR==2 {print $5}' | tr -dc '0-9'; }

# 空间充足则跳过目录清理（返回 0 = 跳过）
gate_skip() {
    case "$PrintX_SpaceGatePct" in ''|0) return 1 ;; esac
    pct=$(df_used_pct)
    [ -z "$pct" ] && return 1
    if [ "$pct" -lt "$PrintX_SpaceGatePct" ]; then
        say "空间充足（已用 ${pct}% < 阈值 ${PrintX_SpaceGatePct}%），跳过目录清理"
        return 0
    fi
    return 1
}

# ---------- 系统缓存回收 ----------
TRIM_MSG="未触发"
pm_trim() {
    [ "$PrintX_PmTrim" = "true" ] || { TRIM_MSG="关闭"; return 0; }
    if ! command -v pm >/dev/null 2>&1; then
        say "跳过 pm trim-caches：环境无 pm"
        TRIM_MSG="不可用（无 pm）"
        return 0
    fi
    avail=$(df_avail_kb)
    [ -n "$avail" ] || { TRIM_MSG="不可用（读不到 df）"; return 0; }
    target=$((PrintX_PmTrimMB * 1024))
    if [ "$avail" -ge "$target" ]; then
        TRIM_MSG="未触发（可用 $((avail / 1024))MB ≥ 目标 ${PrintX_PmTrimMB}MB）"
        return 0
    fi
    if [ "$PrintX_DryRun" = "true" ]; then
        say "演练-将调用 pm trim-caches ${PrintX_PmTrimMB}M（当前可用 $((avail / 1024))MB）"
        TRIM_MSG="演练（将回收至 ${PrintX_PmTrimMB}MB 可用）"
        return 0
    fi
    out=$(pm trim-caches "${PrintX_PmTrimMB}M" 2>&1)
    after=$(df_avail_kb)
    [ -n "$after" ] || after=$avail
    TRIM_MSG="已回收：可用 $((avail / 1024))MB → $((after / 1024))MB${out:+（$out）}"
    say "pm trim-caches ${PrintX_PmTrimMB}M 完成，可用 $((avail / 1024))MB → $((after / 1024))MB"
}

# ---------- 内存回收（真实路径） ----------
MEM_MSG="未触发"
mem_avail_mb() {
    awk '/^MemAvailable:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null
}
mem_cached_mb() {
    awk '/^Cached:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null
}
mem_free_mb() {
    awk '/^MemFree:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null
}

mem_reclaim() {
    [ "$PrintX_MemClean" = "true" ] || { MEM_MSG="关闭"; return 0; }
    before=$(mem_avail_mb)
    [ -n "$before" ] || { MEM_MSG="不可用（读不到 /proc/meminfo）"; return 0; }
    if [ "$before" -ge "$PrintX_MemGateMB" ]; then
        MEM_MSG="未触发（可用 ${before}MB ≥ 阈值 ${PrintX_MemGateMB}MB）"
        return 0
    fi
    if [ "$PrintX_DryRun" = "true" ]; then
        say "演练-将回收内存（当前可用 ${before}MB < 阈值 ${PrintX_MemGateMB}MB）"
        MEM_MSG="演练（当前可用 ${before}MB，低于阈值 ${PrintX_MemGateMB}MB）"
        return 0
    fi

    before_cache=$(mem_cached_mb); [ -n "$before_cache" ] || before_cache=0
    before_free=$(mem_free_mb); [ -n "$before_free" ] || before_free=0

    note=""
    if [ "$PrintX_DropCaches" = "true" ]; then
        sync
        if echo 3 > /proc/sys/vm/drop_caches 2>/dev/null; then
            note="drop_caches 成功"
            say "drop_caches 完成"
        else
            note="drop_caches 失败"
            say "drop_caches 写入失败"
        fi
    fi
    if [ "$PrintX_KillBg" = "true" ] && command -v am >/dev/null 2>&1; then
        am kill-all >/dev/null 2>&1 && note="$note；已 am kill-all"
        say "am kill-all 已执行"
    fi

    after=$(mem_avail_mb); [ -n "$after" ] || after=$before
    after_cache=$(mem_cached_mb); [ -n "$after_cache" ] || after_cache=$before_cache
    after_free=$(mem_free_mb); [ -n "$after_free" ] || after_free=$before_free
    freed=$((before_cache - after_cache))
    freedfree=$((after_free - before_free))
    # 说明：MemAvailable 本身已把可回收的页面缓存算进"可用"，所以 drop_caches 后它未必上升；
    # 真正能看见的收益是 Cached 下降、MemFree 上升，两个都报。
    MEM_MSG="已回收：页面缓存 ${before_cache}MB → ${after_cache}MB（-${freed}MB），空闲 ${before_free}MB → ${after_free}MB（+${freedfree}MB），可用 ${before}MB → ${after}MB${note:+（$note）}"
    say "内存回收完成：页面缓存 -${freed}MB，空闲 +${freedfree}MB，可用 ${before}MB → ${after}MB"
}

# ---------- 回收站 ----------
SESSION=""
TRASHED=0
TRASHKB=0
PURGED=0
PURGEKB=0

trash_session() {
    [ -n "$SESSION" ] && return 0
    SESSION="$TRASH/$(date +%s)"
    mkdir -p "$SESSION" 2>/dev/null || SESSION=""
}

trash_put() {
    p="$1"
    [ "$PrintX_Trash" = "true" ] || return 1
    trash_session
    [ -z "$SESSION" ] && return 1
    base=$(basename "$p")
    dst="$SESSION/$base"
    [ -e "$dst" ] && dst="$SESSION/${base}.$RANDOM"
    if mv "$p" "$dst" 2>/dev/null; then
        kb=$(du -sk "$dst" 2>/dev/null | awk '{print $1}')
        [ -z "$kb" ] && kb=0
        [ -d "$SESSION/manifest" ] && rm -f "$SESSION/manifest"
        printf '%s\t%s\t%s\n' "$(date +%s)" "$p" "$kb" >> "$SESSION/manifest"
        TRASHED=$((TRASHED + 1))
        TRASHKB=$((TRASHKB + kb))
        say "移入回收站 $p (${kb}KB)"
        return 0
    fi
    return 1
}

trash_purge() {
    [ "$PrintX_Trash" = "true" ] || return 0
    [ -d "$TRASH" ] || return 0
    now=$(date +%s)
    expire=$((PrintX_TrashDays * 86400))
    for d in $(ls "$TRASH" 2>/dev/null | sort -n); do
        p="$TRASH/$d"
        [ -d "$p" ] || continue
        age=$((now - d))
        [ "$age" -lt 0 ] && continue
        if [ "$age" -ge "$expire" ]; then
            kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
            [ -z "$kb" ] && kb=0
            rm -rf "$p" 2>/dev/null && {
                PURGED=$((PURGED + 1)); PURGEKB=$((PURGEKB + kb))
                say "回收站过期真删 $d (${kb}KB)"
            }
        fi
    done
    max=$((PrintX_TrashMaxMB * 1024))
    [ "$max" -le 0 ] && return 0
    while :; do
        used=$(du -sk "$TRASH" 2>/dev/null | awk '{print $1}')
        [ -z "$used" ] && break
        [ "$used" -le "$max" ] && break
        oldest=$(ls "$TRASH" 2>/dev/null | sort -n | head -1)
        [ -z "$oldest" ] && break
        kb=$(du -sk "$TRASH/$oldest" 2>/dev/null | awk '{print $1}')
        [ -z "$kb" ] && kb=0
        rm -rf "$TRASH/$oldest" 2>/dev/null || break
        PURGED=$((PURGED + 1)); PURGEKB=$((PURGEKB + kb))
        say "回收站超配额真删 $oldest (${kb}KB)"
    done
}

# ---------- 删除 ----------
DIR=0
FILE=0
SKIPPED=0

# 取证/日志目录（显式放行，但仅限其中超过保留天数的文件）
forensic_path() {
    case "$1" in
        /data/anr/*|/data/tombstones/*|/data/system/dropbox/*|/data/log/*) return 0 ;;
    esac
    return 1
}

# 系统垃圾文件（跨平台垃圾、缩略图缓存、LOST.DIR、孤儿 apk）——允许越过白名单
junk_path() {
    case "$1" in
        */.DS_Store|*/._*|*/Thumbs.db) return 0 ;;
        */DCIM/.thumbnails|*/DCIM/.thumbnails/*|*/Pictures/.thumbnails|*/Pictures/.thumbnails/*) return 0 ;;
        */LOST.DIR|*/LOST.DIR/*) return 0 ;;
        /data/app/*.apk) return 0 ;;
    esac
    return 1
}

delete_path() {
    p="$1"
    if hard_denied "$p"; then say "已跳过(保护路径): $p"; SKIPPED=$((SKIPPED + 1)); return 0; fi
    if whitelisted "$p" && ! forensic_path "$p" && ! junk_path "$p"; then say "已跳过(白名单): $p"; SKIPPED=$((SKIPPED + 1)); return 0; fi

    pkg=$(pkg_of_path "$p")
    if [ -n "$pkg" ] && [ "$PrintX_AllowAppData" != "true" ] && ! is_cache_path "$p"; then
        say "已跳过(应用数据，非缓存): $p"; SKIPPED=$((SKIPPED + 1)); return 0
    fi
    if [ -n "$pkg" ] && [ "$PrintX_SkipRunning" = "true" ] && pidof "$pkg" >/dev/null 2>&1; then
        say "已跳过(应用运行中 $pkg): $p"; SKIPPED=$((SKIPPED + 1)); return 0
    fi

    [ -e "$p" ] || return 0
    kind="文件夹"
    [ -f "$p" ] && kind="文件"

    if [ "$PrintX_DryRun" = "true" ]; then
        say "演练-将删除${kind} $p"
        return 0
    fi

    if trash_put "$p"; then
        if [ "$kind" = "文件夹" ]; then DIR=$((DIR + 1)); else FILE=$((FILE + 1)); fi
        return 0
    fi

    if rm -rf "$p" 2>/dev/null; then
        if [ "$kind" = "文件夹" ]; then DIR=$((DIR + 1)); else FILE=$((FILE + 1)); fi
        say "删除${kind} $p"
    fi
}

# ---------- 系统日志/取证 + 系统垃圾（v1.3.7） ----------
JUNK_MSG="未执行"
JUNK_PLANNED=0

junk_apply_list() {
    [ -s "$CONF_DIR/.junk.list" ] || { rm -f "$CONF_DIR/.junk.list"; return 0; }
    n=$(wc -l < "$CONF_DIR/.junk.list" 2>/dev/null | tr -dc '0-9')
    [ -n "$n" ] && JUNK_PLANNED=$((JUNK_PLANNED + n))
    while IFS= read -r x; do
        [ -e "$x" ] && delete_path "$x"
    done < "$CONF_DIR/.junk.list"
    rm -f "$CONF_DIR/.junk.list"
}

junk_list_dir_files() {
    # 参数：$1=目录 $2=保留天数：只清该目录下超过保留天数的文件，目录本身不动
    d="$1"; days="$2"
    [ -d "$d" ] || return 0
    find "$d" -type f -mtime +"$days" 2>/dev/null > "$CONF_DIR/.junk.list"
    junk_apply_list
}

sys_junk_clean() {
    [ "$GATE" = "执行" ] || { JUNK_MSG="跳过（空间充足）"; return 0; }
    if [ "$PrintX_LogClean" != "true" ] && [ "$PrintX_JunkClean" != "true" ]; then
        JUNK_MSG="关闭"
        return 0
    fi

    log_before=$((FILE + DIR))
    av_before=$(df_avail_kb); [ -n "$av_before" ] || av_before=0

    # 日志与取证：只清超过保留天数的文件，目录本身不动
    if [ "$PrintX_LogClean" = "true" ]; then
        for d in /data/anr /data/tombstones /data/system/dropbox /data/log; do
            junk_list_dir_files "$d" "$PrintX_LogKeepDays"
        done
    fi

    # 系统垃圾：缩略图整目录 / LOST.DIR / 跨平台垃圾文件 / /data/app 孤儿安装包
    if [ "$PrintX_JunkClean" = "true" ]; then
        # 缩略图缓存：清超过保留天数的缩略图文件，保留 .nomedia/.database_uuid 让目录结构完整
        for d in /data/media/0/DCIM/.thumbnails /data/media/0/Pictures/.thumbnails; do
            [ -d "$d" ] || continue
            find "$d" -type f -mtime +"$PrintX_JunkKeepDays" ! -name ".nomedia" ! -name ".database_uuid" 2>/dev/null > "$CONF_DIR/.junk.list"
            junk_apply_list
        done

        find /data/media/0 -maxdepth 5 \( -name ".DS_Store" -o -name "._*" -o -name "Thumbs.db" \) -type f -mtime +"$PrintX_JunkKeepDays" 2>/dev/null > "$CONF_DIR/.junk.list"
        junk_apply_list

        # LOST.DIR（文件系统丢失簇目录，整体可删）
        find /data/media/0 -maxdepth 2 -name "LOST.DIR" -type d 2>/dev/null > "$CONF_DIR/.junk.list"
        junk_apply_list

        # /data/app 根目录下不属于任何包目录的 apk 残留（系统安装后遗留）
        find /data/app -maxdepth 1 -type f -name "*.apk" 2>/dev/null > "$CONF_DIR/.junk.list"
        junk_apply_list
    fi

    log_after=$((FILE + DIR))
    av_after=$(df_avail_kb); [ -n "$av_after" ] || av_after=$av_before
    junk_n=$((log_after - log_before))
    freed=$((av_after - av_before))
    if [ "$PrintX_DryRun" = "true" ]; then
        JUNK_MSG="演练：命中 ${JUNK_PLANNED} 项（日志/取证 >${PrintX_LogKeepDays}天，垃圾 >${PrintX_JunkKeepDays}天）"
    else
        JUNK_MSG="日志/取证 >${PrintX_LogKeepDays}天、垃圾 >${PrintX_JunkKeepDays}天：处理 ${junk_n} 项，释放 ${freed}KB"
        [ "$junk_n" -gt 0 ] && say "系统垃圾清理：${junk_n} 项，释放 ${freed}KB"
    fi
}

# ---------- 主流程 ----------
rotate_log
if [ "$MODE" = "mem" ]; then
    mem_reclaim
    echo "内存回收：$MEM_MSG"
    exit 0
fi
pm_trim
[ "$MODE" = "trim" ] || mem_reclaim

if [ "$MODE" = "trim" ]; then
    exit 0
fi

if gate_skip; then GATE="跳过（空间充足）"; else GATE="执行"; fi

if [ "$GATE" = "执行" ] && [ "$PrintX_Blacklist_check" = "true" ] && [ -f "$BLACK_file" ]; then
    while IFS= read -r entry || [ -n "$entry" ]; do
        entry="${entry%$'\r'}"
        case "$entry" in ''|\#*) continue ;; esac
        case "$entry" in
            *[\*\?\[]*)
                for f in $entry; do
                    [ -e "$f" ] || continue
                    delete_path "$f"
                done
                ;;
            *) [ -e "$entry" ] && delete_path "$entry" ;;
        esac
    done < "$BLACK_file"
fi

if [ "$GATE" = "执行" ] && [ "$PrintX_A" = "true" ]; then
    if [ "$PrintX_C" = "true" ]; then
        find "$PrintX_B" -mindepth 1 -type d -empty 2>/dev/null > "$CONF_DIR/.empty.list"
    else
        find "$PrintX_B" -mindepth 1 -maxdepth 1 -type d -empty 2>/dev/null > "$CONF_DIR/.empty.list"
    fi
    if [ -s "$CONF_DIR/.empty.list" ]; then
        while IFS= read -r d; do
            hard_denied "$d" && continue
            whitelisted "$d" && continue
            if [ "$PrintX_DryRun" = "true" ]; then
                say "演练-将删除空文件夹 $d"
            elif trash_put "$d"; then
                :
            else
                rmdir "$d" 2>/dev/null && say "删除空文件夹 $d"
            fi
        done < "$CONF_DIR/.empty.list"
    fi
    rm -f "$CONF_DIR/.empty.list"
fi

sys_junk_clean

trash_purge

# ---------- 计数（原子写入） ----------
if [ -f "$TIMES_file" ]; then
    . "$TIMES_file"
fi
DIRS=$(( ${DIRS:-0} + DIR ))
FILES=$(( ${FILES:-0} + FILE ))
printf 'DIRS=%s\nFILES=%s\n' "$DIRS" "$FILES" > "$TIMES_file.tmp" 2>/dev/null &&
    mv -f "$TIMES_file.tmp" "$TIMES_file" 2>/dev/null

# ---------- 摘要 ----------
if [ "$PrintX_Summary" = "true" ]; then
    avail=$(df_avail_kb)
    [ -n "$avail" ] || avail=0
    {
        echo "时间：$(date +"%Y-%m-%d %H:%M:%S")"
        echo "模式：$([ "$PrintX_DryRun" = "true" ] && echo 演练 || echo 正式)"
        echo "目录清理：$GATE"
        echo "系统缓存回收：$TRIM_MSG"
        echo "内存回收：$MEM_MSG"
        echo "系统垃圾清理：$JUNK_MSG"
        echo "移入回收站：$TRASHED 项 / ${TRASHKB}KB"
        echo "回收站真删：$PURGED 项 / ${PURGEKB}KB"
        echo "直接删除：${DIR} 文件夹 / ${FILE} 文件"
        echo "被跳过条目：$SKIPPED"
        echo "当前可用：$((avail / 1024))MB（已用 $(df_used_pct)%）"
    } > "$SUM_file.tmp" 2>/dev/null && mv -f "$SUM_file.tmp" "$SUM_file" 2>/dev/null
fi

exit 0
