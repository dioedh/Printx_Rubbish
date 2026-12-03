#!/system/bin/sh
# 缓存与空目录清理 — 单一总脚本
# 作者：Delete&
#
# 用法：sh printx.sh <命令>
#   clean / 空        执行一轮清理
#   dry               演练（只记日志，不实际删除/移动/回收）
#   trim              仅系统缓存回收（pm trim-caches）
#   mem               仅内存回收
#   report            输出最近一次摘要
#   check <路径>      判断某个路径会不会被清理
#   trash             列出回收站批次
#   restore <批次>    还原某批次
#   purge <批次|all>  真删批次 / 清空回收站
#   status            运行状态
#   on | off | toggle 仓库跳转开关
#   menu              Magisk「操作」按钮入口（状态 + 按需打开仓库）
#   service           开机引导（根目录 service.sh 调用）
#   watch             crond 存活看护（常驻）
#   guard [--quiet]   idmap 守卫（幂等单次）
#   volkey            音量键监听（常驻）
#
# 设计原则：
#   1. 默认只清理明确的缓存/日志类路径，绝不触碰应用数据（databases / files / lib / assets / plugins）。
#   2. 目标应用进程存活时跳过该条目（避免删除正在使用的文件导致崩溃）。
#   3. 白名单按前缀匹配（父目录条目可保护其下所有子路径）。
#   4. 核心系统目录硬保护，任何配置都无法越权删除。
#   5. 删除先进回收站，到期或超配额才真删，误删可回滚。
#   6. 可按剩余空间触发：空间充足时跳过目录清理，只做系统级缓存回收。
#   7. 内存回收走真实内核路径（drop_caches 等），不做"先吃满再释放"的表演式清理。

CMD="$1"

# ---------- 定位模块根 ----------
# 优先级：PX_MODULE_PATH（测试/沙箱）> 脚本自身所在目录（Magisk 在模块根执行）> 常见模块路径
MODULE_PATH="${PX_MODULE_PATH:-}"
if [ -z "$MODULE_PATH" ]; then
    _self=$(dirname "$0" 2>/dev/null)
    if [ -n "$_self" ] && [ -f "$_self/module.prop" ]; then
        MODULE_PATH=$(cd "$_self" 2>/dev/null && pwd)
    fi
fi
if [ -z "$MODULE_PATH" ]; then
    for _base in /data/adb/modules /data/adb/ksu/modules /data/adb/ap/modules; do
        if [ -d "$_base/Printx_Rubbish" ]; then
            MODULE_PATH="$_base/Printx_Rubbish"
            break
        fi
    done
fi
[ -z "$MODULE_PATH" ] && MODULE_PATH="/data/adb/modules/Printx_Rubbish"

CONF_DIR="${PX_CONF_DIR:-/data/media/0/Android/PrintX/清理垃圾}"
CONF_file="$CONF_DIR/配置文件.conf"
BLACK_file="$CONF_DIR/黑名单.conf"
WHITE_file="$CONF_DIR/白名单.conf"
LOG_file="$CONF_DIR/Clear.log"
TIMES_file="$CONF_DIR/Times"
SUM_file="$CONF_DIR/最近一次.txt"
GUARD_LOG="$CONF_DIR/IdmapGuard.log"
TRASH="$CONF_DIR/.trash"

# 运行时文件（锁/FIFO/pid）不放 sdcard：FUSE 上被 MediaProvider 或清理流程删过，
# 真机上出现过锁目录莫名消失。默认落 /data/adb/PrintX/run（ext4，root 独占）；
# 沙箱传了 PX_CONF_DIR 时跟着它走，避免和真机实例抢同一把锁。
if [ -n "${PX_RUN_DIR:-}" ]; then
    RUN_DIR="$PX_RUN_DIR"
elif [ -n "${PX_CONF_DIR:-}" ]; then
    RUN_DIR="$CONF_DIR/run"
else
    RUN_DIR="/data/adb/PrintX/run"
fi

mkdir -p "$CONF_DIR" 2>/dev/null
mkdir -p "$RUN_DIR" 2>/dev/null
chmod 700 "$RUN_DIR" 2>/dev/null

say() { echo "$(date +"%Y-%m-%d %H:%M:%S") $1" >> "$LOG_file" 2>/dev/null; }

# ---------- 默认配置 ----------
if [ ! -f "$CONF_file" ]; then
cat > "$CONF_file" <<'EOF'
# 缓存与空目录清理配置
# 作者：Delete&
# 以下选项.开启填入：true，关闭填入：false

# 是否启用空文件夹扫描（变量名沿用 PrintX_A，改名会让本项失效）
PrintX_A=true

# 空文件夹扫描目标目录（变量名沿用 PrintX_B）
PrintX_B=/data/media/0

# 是否递归扫描子目录；false 只扫目标目录第一层（变量名沿用 PrintX_C）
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

# 执行周期：hourly（每小时）/ 6h（每 6 小时）/ daily（每天 4 点）
PrintX_Schedule=hourly

# 仅在充电时执行清理（省电）
PrintX_OnlyCharging=false

# 仅在息屏时执行清理（不打扰）
PrintX_OnlyIdleScreen=false

# OTA / 系统更新包残留（/data/ota_package、/data/updates、/data/system/ota）
PrintX_OtaClean=true

# 系统重建型缓存（package_cache、heapdump；resource-cache 严禁清；默认关闭，删 package_cache 的副作用未实测）
PrintX_SysCacheClean=false

# WebView / Chromium 缓存（只清 Cache 类子目录，不碰 Cookies 与 Local Storage）
PrintX_WebViewClean=true

# 通用应用外部缓存 /sdcard/Android/data/*/cache，按过期天数清理（默认关闭）
PrintX_AppDataCacheClean=false
PrintX_AppDataCacheDays=30

# /data/local/tmp 超期文件（默认关闭）
PrintX_TmpClean=false
PrintX_TmpKeepDays=7

# idmap 守卫（/data/resource-cache 被清会让全机应用无法启动，异常自动重建）
PrintX_IdmapGuard=true
PrintX_IdmapMin=30
EOF
fi
# ---------- 配置加载 ----------
# 逐行解析 key=value，不做 source。
# 配置文件在 /data/media/0（用户可写），一旦某行被改坏或被人塞进命令，
# source 会把它当 sh 语句执行——改坏一个字就刷一屏报错，恶意内容还会以 root 跑。
load_conf() {
    _cf="$1"
    _cfq="$2"
    [ -f "$_cf" ] || return 0
    _cfbad=0
    while IFS= read -r _cf_line || [ -n "$_cf_line" ]; do
        case "$_cf_line" in
            ''|\#*) continue ;;
            PrintX_*=*) ;;
            *) _cfbad=$((_cfbad + 1)); continue ;;
        esac
        _cfk=${_cf_line%%=*}
        _cfv=${_cf_line#*=}
        case "$_cfk" in
            PrintX_[A-Za-z_]*) eval "$_cfk=\$_cfv" ;;
            *) _cfbad=$((_cfbad + 1)); continue ;;
        esac
    done < "$_cf"
    if [ "$_cfbad" -gt 0 ] && [ "$_cfq" != "quiet" ]; then
        echo "配置有 $_cfbad 行格式不对已忽略（只认 PrintX_xxx=值）"
    fi
    return 0
}
load_conf "$CONF_file"

# 升级后配置缺项补齐：只把缺失的键追加到文件末尾，已有的值一律不动；演练模式不写文件
ensure_conf_keys() {
    [ -f "$CONF_file" ] || return 0
    [ -w "$CONF_file" ] || return 0
    [ "$PrintX_DryRun" = "true" ] && return 0
    _nk=0
    _nbuf=""
    for _k in PrintX_A PrintX_B PrintX_C PrintX_Blacklist_check PrintX_DryRun \
        PrintX_SkipRunning PrintX_AllowAppData PrintX_LogMaxKB PrintX_PmTrim PrintX_PmTrimMB \
        PrintX_MemClean PrintX_MemGateMB PrintX_DropCaches PrintX_KillBg PrintX_SpaceGatePct \
        PrintX_Trash PrintX_TrashDays PrintX_TrashMaxMB PrintX_Summary PrintX_LogClean \
        PrintX_LogKeepDays PrintX_JunkClean PrintX_JunkKeepDays PrintX_Schedule \
        PrintX_OnlyCharging PrintX_OnlyIdleScreen PrintX_OtaClean PrintX_SysCacheClean \
        PrintX_WebViewClean PrintX_AppDataCacheClean PrintX_AppDataCacheDays PrintX_TmpClean \
        PrintX_TmpKeepDays PrintX_IdmapGuard PrintX_IdmapMin PrintX_RepoKey PrintX_RepoURL; do
        grep -q "^$_k=" "$CONF_file" 2>/dev/null && continue
        eval "_kv=\$$_k"
        [ -n "$_kv" ] || continue
        _nbuf="$_nbuf$_k=$_kv
"
        _nk=$((_nk + 1))
    done
    [ "$_nk" -eq 0 ] && return 0
    {
        printf '\n# ---- 升级时自动补充的新增配置项（%s）----\n' "$(date +%F 2>/dev/null)"
        printf '%s' "$_nbuf"
    } >> "$CONF_file" 2>/dev/null
    echo "配置文件已补充 $_nk 个新增配置项"
    return 0
}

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

# 执行周期与条件
PrintX_Schedule=${PrintX_Schedule:-hourly}
PrintX_OnlyCharging=${PrintX_OnlyCharging:-false}
PrintX_OnlyIdleScreen=${PrintX_OnlyIdleScreen:-false}

# 额外缓存/残留清理
PrintX_OtaClean=${PrintX_OtaClean:-true}
PrintX_SysCacheClean=${PrintX_SysCacheClean:-false}
PrintX_WebViewClean=${PrintX_WebViewClean:-true}
PrintX_AppDataCacheClean=${PrintX_AppDataCacheClean:-false}
PrintX_AppDataCacheDays=${PrintX_AppDataCacheDays:-30}
PrintX_TmpClean=${PrintX_TmpClean:-false}
PrintX_TmpKeepDays=${PrintX_TmpKeepDays:-7}

# idmap 守卫：/data/resource-cache 被清空会让 zygote SIGABRT、所有新应用起不来
PrintX_IdmapGuard=${PrintX_IdmapGuard:-true}
PrintX_IdmapMin=${PrintX_IdmapMin:-30}

PrintX_RepoKey=${PrintX_RepoKey:-true}
PrintX_RepoURL=${PrintX_RepoURL:-https://github.com/dioedh?tab=repositories}

# ---------- 子命令归一 ----------
# 未知子命令必须报错退出，绝不落进清理主流程：
# 手打错一个字（如 dyr）就静默跑一次真清理，是危险行为。
MODE="all"
case "$CMD" in
    ""|clean)   MODE="all" ;;
    dry)        PrintX_DryRun=true; MODE="all" ;;
    trim|mem|report|check|trash|restore|purge) MODE="$CMD" ;;
    *)          MODE="" ;;
esac

# 后台常驻模式（service/watch/guard/volkey）不触碰配置文件
case "$CMD" in
    service|watch|guard|volkey) ;;
    *) ensure_conf_keys ;;
esac
# =====================================================================
# service —— 开机引导（由模块根目录 service.sh 调用）
# =====================================================================
if [ "$CMD" = "service" ]; then

    while [ "$(getprop sys.boot_completed)" != "1" ]; do
        sleep 3
    done
    sleep 5

    # 单实例：两个引导并发跑会互相踩——一个正在清 repo_key.lock、另一个刚建好锁，
    # 结果锁被删掉（真机 14:25:38 出现过 reacquire）；两个还会各起一个 crond 和一份监听。
    # 用 mkdir 原子锁把整段串行化，后来者等前面那个跑完（正常 3~5 秒）。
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
        if [ -n "$_h" ] && [ -d "/proc/$_h" ] && tr "\0" " " < "/proc/$_h/cmdline" 2>/dev/null | grep -q "printx.sh service"; then
            sleep 1
            _i=$((_i + 1))
            continue
        fi
        # 持有者已死（被 kill -9 或换版本）：接管
        rm -rf "$SVC_LOCK" 2>/dev/null
        _i=$((_i + 1))
    done

    # 20 次（约 20 秒）还没拿到锁：多半是上一次引导卡住了。
    # 这里不退出——引导不跑，crond 和看护都起不来，比多起一份更糟。
    # 只留痕，事后能从这个日志看出曾经并发过。
    if [ "$SVC_OWNER" != "1" ]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') 引导锁等待超时，继续执行（可能与其他引导并发）" \
            >> "$MODULE_PATH/service-warn.log" 2>/dev/null
    fi

    # 找可用的 crond：只接受绝对路径且可执行的真二进制
    # 开机环境 PATH 里可能有裸名 crond（command -v 只返回 "crond"），它在 nohup 下不可执行，
    # 起不来 → 定时清理静默失效。裸名一律判无效，回退到 busybox。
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

    # 写 crond 异常日志，同时做 64KB 轮转（只追加会无限增长）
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
        # 回验：起完最多等 3 秒确认进程真在，不在就记一条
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
    # 看护由 `printx.sh watch` 承担，PID 由它自己 echo $$ 写入。
    start_watch() {
        [ -n "$CROND_BIN" ] || return 0
        [ -z "${PX_MODULE_PATH:-}" ] || return 0
        _wp=$(cat "$RUN_DIR/crond_watch.pid" 2>/dev/null)
        if [ -n "$_wp" ] && [ -d "/proc/$_wp" ] && [ "$_wp" != "$$" ] && [ "$_wp" != "$PPID" ]; then
            # 光有进程号不够：历史版本可能把无关进程的号写进来，必须确认 cmdline 是看护
            if tr '\0' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q "printx.sh watch"; then
                return 0
            fi
        fi
        rm -f "$RUN_DIR/crond_watch.pid" 2>/dev/null
        MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
            nohup sh "$MODULE_PATH/printx.sh" watch >/dev/null 2>&1 &
    }

    # 抢不到 service.lock 时不能整体退出：持锁者可能卡住或正在换版本，
    # 直接 exit 会让 crond 与看护长期缺失、定时清理静默失效。
    # 这里只做幂等兜底：缺 crond 补 crond、缺看护补看护，不碰监听与共享文件。
    if [ "$SVC_OWNER" != "1" ]; then
        start_crond
        start_watch
        exit 0
    fi

    # 清理旧版拆分布局留下的脚本：合并成 printx.sh 后它们已无引用，
    # 留着会被旧的 cron.d/root 或残留进程继续拉起，造成两套逻辑同时跑。
    rm -f "$MODULE_PATH/PrintX.sh" "$MODULE_PATH/repo-key.sh" \
          "$MODULE_PATH/crond_watch.sh" "$MODULE_PATH/idmap_guard.sh" 2>/dev/null

    mkdir -p "$MODULE_PATH/cron.d"
    # cron 表达式必须按真实模块根和配置生成：路径写死 /data/adb/modules 时，
    # KernelSU/APatch 上定时任务会静默失效
    PX_SCHED=${PrintX_Schedule:-hourly}
    case "$PX_SCHED" in
        6h) CRON_SPEC="0 */6 * * *" ;;
        daily) CRON_SPEC="0 4 * * *" ;;
        *) CRON_SPEC="0 * * * *" ;;
    esac
    echo "$CRON_SPEC /system/bin/sh $MODULE_PATH/printx.sh clean" > "$MODULE_PATH/cron.d/root"
    chmod 755 "$MODULE_PATH/printx.sh" "$MODULE_PATH/service.sh" "$MODULE_PATH/action.sh" 2>/dev/null

    # 停掉本模块旧的 crond（停完等一下再起，避免 ps 还看得到旧进程导致 start_crond 跳过）
    for pid in $(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}'); do
        kill "$pid" 2>/dev/null
    done
    sleep 1

    start_crond
    start_watch

    # idmap 守卫：/data/resource-cache 被清空会让 zygote SIGABRT、所有新应用起不来。
    # 后台跑，幂等，数量正常时只做一次计数就退出，不拖慢开机。
    (sh "$MODULE_PATH/printx.sh" guard --quiet >/dev/null 2>&1 &)

    # 音量上键跳转作者仓库（可在配置里关闭）
    REPO_ENABLED=${PrintX_RepoKey:-true}

    # 先停掉旧的监听进程：kill -9 + 最多 3 轮确认
    # （旧版本没有 trap，TERM 杀不掉读设备子进程；只发 TERM 还会留下孤儿）
    for round in 1 2 3; do
        pids=$(ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/printx.sh volkey" | grep -v grep | awk '{print $1}')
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
    # 按 "裸 getevent" 全局匹配会误杀别的模块被 init 收养的同类进程；
    # 用路径标记后既精确、又能抓到 timeout 包装被杀后剩下的裸 getevent。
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

    if [ "$REPO_ENABLED" = "true" ]; then
        PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" PX_RUN_DIR="$RUN_DIR" \
            nohup sh "$MODULE_PATH/printx.sh" volkey >/dev/null 2>&1 &
    fi

    exit 0
fi
# =====================================================================
# watch —— crond 存活看护（常驻进程）
# 早前实现在引导里用 `&` + `echo $!` 记 PID，但 Magisk 冷启动的 busybox sh 下
# $! 取到的是脚本自身 PID，导致「pid 文件指向的进程存在 → 判定看护已在跑 → 不再启动」，
# crond 缺失时没人拉起，定时清理静默失效。现在 PID 由本进程自己 echo $$ 写入。
# =====================================================================
if [ "$CMD" = "watch" ]; then
    # 解析 crond：只接受绝对路径且可执行的真二进制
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

    # 单实例：已有别的看护在跑就退出。
    # 引导里的 pid 判定可能因会话重启/重复触发失效，看护自己再兜一层。
    _wpid=$(cat "$RUN_DIR/crond_watch.pid" 2>/dev/null)
    if [ -n "$_wpid" ] && [ "$_wpid" != "$$" ] && [ -d "/proc/$_wpid" ] \
        && tr '\0' ' ' < "/proc/$_wpid/cmdline" 2>/dev/null | grep -q "printx.sh watch"; then
        exit 0
    fi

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
    exit 0
fi

# =====================================================================
# guard —— idmap 守卫（幂等单次）
# /data/resource-cache 下的 idmap 是 zygote fork 新进程时必须打开的资源覆盖映射。
# 运行时被清空会让 zygote 直接 SIGABRT，所有新应用都起不来（v1.3.25 事故）。
# 数量正常立即退出；缺失则按 dumpsys overlay 清单重建。不做任何删除动作。
# =====================================================================
if [ "$CMD" = "guard" ]; then
    GUARD=${PrintX_IdmapGuard:-true}
    MIN=${PrintX_IdmapMin:-30}
    QUIET=0
    [ "$2" = "--quiet" ] && QUIET=1

    glog() { echo "$(date '+%F %T') $1" >> "$GUARD_LOG" 2>/dev/null; [ "$QUIET" = "1" ] || echo "$1"; }
    clog() { say "$1"; }

    [ "$GUARD" = "true" ] || { [ "$QUIET" = "1" ] || echo "idmap 守卫：已关闭"; exit 0; }

    D=/data/resource-cache
    cur=0
    if [ -d "$D" ]; then
        cur=$(ls -1 "$D" 2>/dev/null | grep -c 'idmap$')
    fi

    # 快速路径：上次校验记录的应有数量比当前数量少/相等，说明没缺，直接退出。
    # 但每 24 小时强制完整校验一次：系统 OTA 后 overlay 清单可能变多，
    # 只比数量会漏检（清单 34 个而缓存记 31 个时，31 >= 31 会误判正常）。
    CACHE="$CONF_DIR/.idmapguard.n"
    STAMP="$CONF_DIR/.idmapguard.ts"
    EXPECT=$(cat "$CACHE" 2>/dev/null)
    LAST=$(cat "$STAMP" 2>/dev/null)
    NOW=$(date +%s)
    FORCE=1
    if [ -n "$LAST" ]; then
        case "$LAST" in
            ''|*[!0-9]*) FORCE=1 ;;
            *) [ $((NOW - LAST)) -lt 86400 ] && FORCE=0 ;;
        esac
    fi
    if [ "$FORCE" = "0" ] && [ -n "$EXPECT" ] && [ "$cur" -ge "$EXPECT" ]; then
        [ "$QUIET" = "1" ] || echo "idmap 守卫：正常（${cur} 个）"
        exit 0
    fi

    # 逐项精确校验：清单里每一个 idmap 都要在，缺哪个补哪个。
    # （不用「数量 ≥ 阈值就跳过」的门控——缺 1 个时数量仍可能达标，会漏检。）
    RAW="$CONF_DIR/.idmapguard.raw"
    mkdir -p "$CONF_DIR" 2>/dev/null
    if ! dumpsys overlay > "$RAW" 2>/dev/null || [ ! -s "$RAW" ]; then
        rm -f "$RAW" 2>/dev/null
        if [ "$cur" -ge "$MIN" ]; then
            [ "$QUIET" = "1" ] || echo "idmap 守卫：dumpsys 不可用，按数量判断正常（${cur} 个）"
        else
            glog "dumpsys overlay 不可用且 idmap 仅 ${cur} 个 < ${MIN}，无法自动重建"
            clog "idmap 守卫：清单不可得且仅 ${cur} 个 idmap，请手动重建"
        fi
        exit 0
    fi

    ok=0
    bad=0
    tgt=""
    path=""
    state=""
    while IFS= read -r ln; do
        case "$ln" in
            "  mTargetPackageName"*) tgt=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
            "  mBaseCodePath"*) path=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
            "  mState"*) state=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
            "}"*)
                if [ "$state" = "STATE_ENABLED" ] && [ -n "$tgt" ] && [ -n "$path" ]; then
                    case "$path" in
                        *.frro) : ;;
                        *)
                            if [ "$tgt" = "android" ]; then
                                tapk=/system/framework/framework-res.apk
                            else
                                tapk=$(pm path "$tgt" 2>/dev/null | head -1 | sed 's/^package://')
                            fi
                            if [ -f "$tapk" ] && [ -f "$path" ]; then
                                enc=$(printf '%s' "$path" | sed 's|^/||; s|/|@|g')
                                out="$D/${enc}@idmap"
                                if [ ! -f "$out" ]; then
                                    if idmap2 create --target-apk-path "$tapk" --overlay-apk-path "$path" \
                                            --idmap-path "$out" --ignore-overlayable >/dev/null 2>&1; then
                                        ok=$((ok + 1))
                                    else
                                        bad=$((bad + 1))
                                    fi
                                fi
                            fi
                            ;;
                    esac
                fi
                tgt=""; path=""; state=""
                ;;
        esac
    done < "$RAW"
    rm -f "$RAW" 2>/dev/null

    chown system:system "$D"/*@idmap 2>/dev/null
    chmod 644 "$D"/*@idmap 2>/dev/null
    restorecon -R "$D" 2>/dev/null || chcon u:object_r:resourcecache_data_file:s0 "$D"/*@idmap 2>/dev/null

    now=$(ls -1 "$D" 2>/dev/null | grep -c 'idmap$')
    [ "$now" -gt 0 ] && echo "$now" > "$CACHE" 2>/dev/null
    date +%s > "$STAMP" 2>/dev/null
    if [ "$ok" -eq 0 ] && [ "$bad" -eq 0 ]; then
        [ "$QUIET" = "1" ] || echo "idmap 守卫：正常（${now} 个，清单逐项校验通过）"
    else
        glog "重建完成：新建 ${ok} 个，失败 ${bad} 个，现有 ${now} 个"
        clog "idmap 守卫：新建 ${ok} 个（失败 ${bad}），现有 ${now} 个"
        [ "$QUIET" = "1" ] && echo "补齐 ${ok} 个（失败 ${bad}），现有 ${now}"
    fi
    exit 0
fi
# =====================================================================
# volkey —— 音量键监听（常驻进程）
# 手势：
#   音量上键连按两次（2 秒内）→ 打开作者仓库（受 PrintX_RepoKey 开关控制）
#   音量下键连按两次（2 秒内）→ 关闭仓库跳转开关
# 仅 Magisk 前台才响应，避免日常调音量时误弹浏览器。
# =====================================================================
if [ "$CMD" = "volkey" ]; then
    LOCK="$RUN_DIR/repo_key.pid"
    FIFO="$RUN_DIR/repo_key.fifo"
    GV_PID="$RUN_DIR/repo_key_gv.pid"
    LASTUP="$RUN_DIR/repo_key_lastup"
    LOCK_LOG="$RUN_DIR/repo_key_lock.log"
    RepoURL=${PrintX_RepoURL:-https://github.com/dioedh?tab=repositories}

    # 读设备单次存活上限（秒）。靠它把"本模块的孤儿 reader"与其他模块
    # （如 ccb 用 timeout 30）区分开。
    # 取 15 秒是有意的：主循环阻塞在 FIFO 的 read 上时轮不到锁自检，
    # 锁/FIFO 被外部删掉后唯一的自愈时机就是 reader 到期（read 拿到 EOF，循环重来）。
    READER_TIMEOUT=15

    # 不能硬编码事件设备号：重启/热加载后编号会变。
    # 而且音量上、下键在这台机器上分属不同设备：上键在 pmic_resin，下键在 gpio-keys。
    # 只扫 KEY_VOLUMEUP 会永远收不到下键事件；所以要扫两个键，
    # 并排除耳机按键/触控/haptics 这类也上报音量键的设备（否则戴耳机会误触发）。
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
    # 这样 timeout 包装被杀后留下的裸 getevent 也能抓到，且绝不会碰到别的模块的读设备进程。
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

    # 只有锁属主才清理共享资源：落败实例（同一配置目录里的第二个启动者）退出时
    # 不能删别人的锁、更不能杀掉别人的读设备进程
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
    # 所以信号必须自己 exit，否则"被杀"的实例会继续跑，变成第二个监听。
    on_signal() { cleanup; exit 0; }
    trap cleanup EXIT
    trap on_signal INT TERM HUP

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
            if [ -n "$holder" ] && [ -d "/proc/$holder" ] && tr "\0" " " < "/proc/$holder/cmdline" 2>/dev/null | grep -q "printx.sh volkey"; then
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
        if [ -n "$holder" ] && [ -d "/proc/$holder" ] && tr "\0" " " < "/proc/$holder/cmdline" 2>/dev/null | grep -q "printx.sh volkey"; then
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
    # 切换空窗降到毫秒级。
    while :; do
        [ -d "$MODULE_PATH" ] || break
        # 每轮自检锁：锁目录被外部删掉时原地重建，不退出、不断监听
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
                        ENABLED=${PrintX_RepoKey:-true}
                        URL=${PrintX_RepoURL:-$RepoURL}
                        if [ -f "$CONF_file" ]; then
                            load_conf "$CONF_file" quiet
                            ENABLED=${PrintX_RepoKey:-true}
                            URL=${PrintX_RepoURL:-$RepoURL}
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
                    # 同样要连按两次：单按只是调小音量，不能顺手把开关关掉
                    if [ "$lastdn" != 0 ] && [ $((now - lastdn)) -le 2 ]; then
                        lastdn=0
                        save_ts
                        ENABLED=${PrintX_RepoKey:-true}
                        if [ -f "$CONF_file" ]; then
                            load_conf "$CONF_file" quiet
                            ENABLED=${PrintX_RepoKey:-true}
                        fi
                        [ "$ENABLED" = "true" ] || continue
                        magisk_fg || continue
                        PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" \
                            sh "$MODULE_PATH/printx.sh" off >/dev/null 2>&1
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
fi
# =====================================================================
# status / on / off / toggle / menu —— 状态与开关（Magisk「操作」按钮入口）
# 点「操作」= menu：显示运行状态；仓库跳转开启时同时打开作者仓库页。
# =====================================================================
case "$CMD" in
status|on|off|toggle|menu)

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

    # 注意排除 grep 自身：grep 的命令行里含同样的匹配串，不排除会永远"运行中"
    listener_running() {
        ps -A -o pid,args 2>/dev/null | grep "$MODULE_PATH/printx.sh volkey" | grep -v grep | grep -q .
    }

    start_listener() {
        if listener_running; then
            echo "音量键监听：已在运行"
            return 0
        fi
        PX_MODULE_PATH="$MODULE_PATH" PX_CONF_DIR="$CONF_DIR" PX_RUN_DIR="$RUN_DIR" \
            nohup sh "$MODULE_PATH/printx.sh" volkey >/dev/null 2>&1 &
        sleep 2
        if listener_running; then
            echo "音量键监听：已启动（面具界面内：音量上键双击开仓库，音量下键双击关开关）"
        else
            echo "音量键监听：启动失败"
        fi
    }

    show_status() {
        echo "=== 缓存与空目录清理 ==="
        echo "当前配置：$([ "$PrintX_DryRun" = "true" ] && echo 演练模式 || echo 正式模式)  调度：${PrintX_Schedule}  回收站：$([ "$PrintX_Trash" = "true" ] && echo 开启 || echo 关闭)"
        if [ -f "$SUM_file" ]; then
            echo "--- 上次运行 ---"
            sed -n '1,9p' "$SUM_file"
        else
            echo "--- 上次运行 ---"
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
        if listener_running; then
            echo "音量键监听：运行中"
        else
            echo "音量键监听：未运行"
        fi
        if ps -A -o args 2>/dev/null | grep "printx.sh watch" | grep -v grep | grep -q .; then
            echo "存活看护：运行中"
        else
            echo "存活看护：未运行"
        fi
        memfree=$(awk '/^MemAvailable:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null)
        echo "内存回收：$([ "$PrintX_MemClean" = "true" ] && echo 开启 || echo 关闭)  当前可用 ${memfree:-?}MB（阈值 ${PrintX_MemGateMB}MB）"
        echo "日志/取证：$([ "$PrintX_LogClean" = "true" ] && echo "开启（保留 ${PrintX_LogKeepDays} 天）" || echo 关闭)  系统垃圾：$([ "$PrintX_JunkClean" = "true" ] && echo "开启（保留 ${PrintX_JunkKeepDays} 天）" || echo 关闭)"
        echo "仓库跳转：$([ "$PrintX_RepoKey" = "true" ] && echo 开启 || echo 关闭)（面具界面内双击音量+ 打开）  $PrintX_RepoURL"
    }

    case "$CMD" in
        on) set_repo_key true; start_listener; exit 0 ;;
        off) set_repo_key false; exit 0 ;;
        toggle)
            if [ "$PrintX_RepoKey" = "true" ]; then set_repo_key false; else set_repo_key true; fi
            exit 0
            ;;
        status) show_status; exit 0 ;;
    esac

    # menu
    show_status
    if [ "$PrintX_RepoKey" = "true" ]; then
        start_listener
        input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
        am start --user 0 -a android.intent.action.VIEW -d "$PrintX_RepoURL" >/dev/null 2>&1 &&
            echo "---" && echo "已打开作者仓库"
    else
        echo "---"
        echo "仓库跳转已关闭；开启：sh printx.sh on"
    fi
    exit 0
    ;;
esac
# =====================================================================
# 清理主流程
# =====================================================================

# 未知子命令直接报错：不落到清理流程（打错一个字母就真清理是不可接受的）
if [ -z "$MODE" ]; then
    echo "未知命令：$CMD"
    echo "用法：sh printx.sh <clean|dry|trim|mem|report|check <路径>|trash|restore <批次>|purge <批次|all>|status|on|off|toggle|menu>"
    exit 2
fi

# ---------- 清理互斥锁 ----------
# cron 整点触发时用户可能同时在 WebUI 点「立即清理」。两个进程同时遍历、
# 同时 mv 同一批文件，失败的那个会以为回收站写坏了，白跑一轮还丢批次记录。
# dry 也加锁：dry 会写日志、写摘要、清理回收站过期批次（现在改成只报告），
# 与 clean 并发时摘要会互相覆盖。
CLEAN_LOCK="$RUN_DIR/clean.lock"
CLEAN_OWNER=0
release_clean_lock() { [ "$CLEAN_OWNER" = "1" ] && rm -rf "$CLEAN_LOCK" 2>/dev/null; }
trap release_clean_lock EXIT
if mkdir "$CLEAN_LOCK" 2>/dev/null; then
    echo $$ > "$CLEAN_LOCK/pid" 2>/dev/null
    CLEAN_OWNER=1
else
    _ch=$(cat "$CLEAN_LOCK/pid" 2>/dev/null)
    if [ -n "$_ch" ] && [ -d "/proc/$_ch" ]; then
        echo "另一轮清理正在运行（pid $_ch），本轮跳过"
        exit 0
    fi
    # 持有者已不在（被 kill -9 / 断电）：接手
    rm -rf "$CLEAN_LOCK" 2>/dev/null
    if mkdir "$CLEAN_LOCK" 2>/dev/null; then
        echo $$ > "$CLEAN_LOCK/pid" 2>/dev/null
        CLEAN_OWNER=1
    else
        echo "清理锁建立失败，本轮跳过"
        exit 0
    fi
fi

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
# 只认真正的缓存目录名（cache / Cache / cache2），
# 不用 *.cache / *cache 这种尾部通配——那会把 files/avatarcache 这类
# 应用数据误判成缓存，在 PrintX_AllowAppData=false 时被放行删除。
is_cache_path() {
    case "$1" in
        */cache|*/cache/|*/cache/*) return 0 ;;
        */Cache|*/Cache/|*/Cache/*) return 0 ;;
        */cache2|*/cache2/|*/cache2/*) return 0 ;;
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
        # 记 4 列：时间戳 / 原始路径 / 落盘文件名 / 大小KB。第 3 列让 restore 能精确找回，
        # 不依赖 basename（重名时落盘名带 .RANDOM 后缀）。旧批次只有 3 列，restore 里兼容。
        printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$p" "$(basename "$dst")" "$kb" >> "$SESSION/manifest"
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

    # 演练模式只报告不删。回收站里是用户还能还原的东西，
    # 「演练（不删除）」就必须连回收站的过期清理一起停掉，
    # 否则点一次演练就把过期批次真删了，与按钮承诺相反。
    if [ "$PrintX_DryRun" = "true" ]; then
        for d in $(ls "$TRASH" 2>/dev/null | sort -n); do
            p="$TRASH/$d"
            [ -d "$p" ] || continue
            age=$((now - d))
            [ "$age" -lt 0 ] && continue
            [ "$age" -ge "$expire" ] && say "演练-将真删过期批次 $d（未执行）"
        done
        return 0
    fi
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

    # 回收站写入失败要分两种情况，不能一律硬删：
    #   - 用户主动把回收站关了：本来就该直删，日志写明"回收站已关闭"
    #   - 开着回收站却失败（磁盘满、FUSE 异常、并发时被另一轮抢走）：
    #     这时硬删等于骗人——用户以为还能还原，文件其实已经没了。一律跳过留痕。
    if [ "$PrintX_Trash" != "true" ]; then
        if rm -rf "$p" 2>/dev/null; then
            if [ "$kind" = "文件夹" ]; then DIR=$((DIR + 1)); else FILE=$((FILE + 1)); fi
            say "删除${kind} $p（回收站已关闭）"
        fi
    else
        say "已跳过(回收站写入失败): $p"
        SKIPPED=$((SKIPPED + 1))
    fi
}

# ---------- 系统日志/取证 + 系统垃圾 ----------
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

# ---------- 额外缓存/残留清理 ----------
# 这些目标不进回收站：都是系统可重建的缓存或已废弃的安装包，直删省时间省空间。
# 路径全部写死，不做通配递归，避免误伤。
EXTRA_MSG="未执行"
EXTRA_N=0
EXTRA_KB=0
EXTRA_SKIP=0

# 额外清理同样尊重用户白名单：白名单里的路径/其子项一律不删。
# （hard_denied 不在此处套用——本段目标全部写死，套用会让 /data/system、
#  /data/local/tmp 下的既定目标整体失效；用户想保留就写进白名单.conf）
extra_allowed() {
    if whitelisted "$1"; then
        say "跳过(白名单) $1"
        EXTRA_SKIP=$((EXTRA_SKIP + 1))
        return 1
    fi
    return 0
}

# 白名单里是否存在某路径的子项（用于避免整目录删除吞掉白名文件）
white_prefix() {
    [ -f "$WHITE_file" ] || return 1
    while IFS= read -r w || [ -n "$w" ]; do
        w="${w%$'\r'}"
        case "$w" in ''|\#*) continue ;; esac
        case "$w" in "$1"/*) return 0 ;; esac
    done < "$WHITE_file"
    return 1
}

# 额外清理的硬禁止路径：不论配置怎么开、白名单怎么写，都绝对不删。
# /data/resource-cache 是 idmap 存放地，删掉会让 zygote SIGABRT、所有应用起不来。
extra_forbidden() {
    case "$1" in
        /data/resource-cache|/data/resource-cache/*) return 0 ;;
        /data/dalvik-cache|/data/dalvik-cache/*) return 0 ;;
    esac
    return 1
}

extra_rm() {
    p="$1"
    [ -e "$p" ] || return 0
    if extra_forbidden "$p"; then
        say "拒绝删除(硬禁止) $p"
        EXTRA_SKIP=$((EXTRA_SKIP + 1))
        return 0
    fi
    extra_allowed "$p" || return 0
    # 目录内若含白名单子项，不整删，下钻逐项判断
    if [ -d "$p" ] && ! [ -L "$p" ] && white_prefix "$p"; then
        for x in "$p"/* "$p"/.[!.]* "$p"/..?*; do
            [ -e "$x" ] || continue
            extra_rm "$x"
        done
        return 0
    fi
    kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
    [ -z "$kb" ] && kb=0
    if [ "$PrintX_DryRun" = "true" ]; then
        say "演练-将删除(额外) $p (${kb}KB)"
        EXTRA_N=$((EXTRA_N + 1))
        EXTRA_KB=$((EXTRA_KB + kb))
        return 0
    fi
    if rm -rf "$p" 2>/dev/null; then
        EXTRA_N=$((EXTRA_N + 1))
        EXTRA_KB=$((EXTRA_KB + kb))
        say "删除(额外) $p (${kb}KB)"
    fi
}

# 清空某目录下的所有条目，保留目录本身
extra_empty_dir() {
    d="$1"
    [ -d "$d" ] || return 0
    if extra_forbidden "$d"; then
        say "拒绝清空(硬禁止) $d"
        EXTRA_SKIP=$((EXTRA_SKIP + 1))
        return 0
    fi
    extra_allowed "$d" || return 0
    for x in "$d"/* "$d"/.[!.]* "$d"/..?*; do
        [ -e "$x" ] || continue
        extra_rm "$x"
    done
}

extra_clean() {
    [ "$GATE" = "执行" ] || { EXTRA_MSG="跳过（空间充足）"; return 0; }

    # 1. OTA / 更新包残留
    if [ "$PrintX_OtaClean" = "true" ]; then
        for d in /data/ota_package /data/updates /data/system/ota; do
            extra_empty_dir "$d"
        done
    fi

    # 2. 系统重建型缓存
    # 严禁清 /data/resource-cache：其中是 idmap（系统资源覆盖映射），
    # 只在开机时由系统生成，运行时删除会让 zygote fork 新进程时 SIGABRT，
    # 导致所有新应用都无法启动（v1.3.25 真实事故）。已永久移出目标列表，
    # 并在 extra_forbidden() 中兜底拦截。
    if [ "$PrintX_SysCacheClean" = "true" ]; then
        for d in /data/system/package_cache /data/system/heapdump; do
            extra_empty_dir "$d"
        done
    fi

    # 3. WebView / Chromium 缓存：只清 Cache 类目录内的内容
    #    Cookies / Local Storage / IndexedDB 一律不动，避免掉登录态
    if [ "$PrintX_WebViewClean" = "true" ]; then
        find /data/data /data/user_de/0 -maxdepth 8 -type d -path "*/app_webview/*" \
            \( -name Cache -o -name "Code Cache" -o -name GPUCache -o -name "HTTP Cache" -o -name CacheStorage \) 2>/dev/null > "$CONF_DIR/.extra.list"
        while IFS= read -r d; do
            [ -d "$d" ] || continue
            extra_empty_dir "$d"
        done < "$CONF_DIR/.extra.list"
        rm -f "$CONF_DIR/.extra.list"
    fi

    # 4. 通用外部缓存（默认关闭，按过期天数）
    if [ "$PrintX_AppDataCacheClean" = "true" ]; then
        find /data/media/0/Android/data -maxdepth 3 -type d -name cache 2>/dev/null > "$CONF_DIR/.extra.list"
        while IFS= read -r d; do
            [ -d "$d" ] || continue
            find "$d" -mindepth 1 -mtime +"$PrintX_AppDataCacheDays" 2>/dev/null > "$CONF_DIR/.extra.list2"
            while IFS= read -r x; do
                [ -e "$x" ] || continue
                extra_rm "$x"
            done < "$CONF_DIR/.extra.list2"
        done < "$CONF_DIR/.extra.list"
        rm -f "$CONF_DIR/.extra.list" "$CONF_DIR/.extra.list2"
    fi

    # 5. /data/local/tmp 超期文件（默认关闭，只删文件不删目录）
    if [ "$PrintX_TmpClean" = "true" ]; then
        find /data/local/tmp -mindepth 1 -maxdepth 1 -type f -mtime +"$PrintX_TmpKeepDays" 2>/dev/null > "$CONF_DIR/.extra.list"
        while IFS= read -r x; do
            [ -e "$x" ] || continue
            extra_rm "$x"
        done < "$CONF_DIR/.extra.list"
        rm -f "$CONF_DIR/.extra.list"
    fi

    if [ "$PrintX_DryRun" = "true" ]; then
        EXTRA_MSG="演练：命中 ${EXTRA_N} 项（${EXTRA_KB}KB）"
    else
        EXTRA_MSG="清理 ${EXTRA_N} 项，释放 ${EXTRA_KB}KB"
    fi
    [ "$EXTRA_SKIP" -gt 0 ] && EXTRA_MSG="$EXTRA_MSG，白名单跳过 ${EXTRA_SKIP} 项"
    [ "$EXTRA_SKIP" -gt 0 ] && say "额外清理白名单跳过 ${EXTRA_SKIP} 项"
}

# ---------- 子命令：只读/回收站操作，不进清理流程 ----------
case "$MODE" in
check)
    shift
    target="$*"
    if [ -z "$target" ]; then
        echo "用法：sh printx.sh check <路径>"
        exit 1
    fi
    if [ ! -e "$target" ]; then
        echo "路径不存在：$target"
        exit 1
    fi
    echo "路径：$target"
    if hard_denied "$target"; then
        echo "结论：不会清理（硬保护路径）"
        exit 0
    fi
    if extra_forbidden "$target"; then
        echo "结论：不会清理（额外清理硬禁止路径：系统关键，删了会让应用无法启动）"
        exit 0
    fi
    if whitelisted "$target" && ! forensic_path "$target" && ! junk_path "$target"; then
        echo "结论：不会清理（命中白名单）"
        exit 0
    fi
    _pkg=$(pkg_of_path "$target")
    if [ -n "$_pkg" ]; then
        echo "属于应用：$_pkg"
        if [ "$PrintX_AllowAppData" != "true" ] && ! is_cache_path "$target"; then
            echo "结论：不会清理（应用数据且不是缓存目录）"
            exit 0
        fi
        if [ "$PrintX_SkipRunning" = "true" ] && pidof "$_pkg" >/dev/null 2>&1; then
            echo "结论：本轮不清理（应用正在运行，进程退出后会清）"
            exit 0
        fi
    fi
    echo "结论：会被清理（进回收站，保留 ${PrintX_TrashDays} 天可还原）"
    exit 0
    ;;
trash)
    if [ ! -d "$TRASH" ]; then
        echo "回收站为空"
        exit 0
    fi
    printf '批次\t项数\t大小KB\n'
    for d in $(ls "$TRASH" 2>/dev/null | sort -n); do
        p="$TRASH/$d"
        [ -d "$p" ] || continue
        _n=$(grep -c . "$p/manifest" 2>/dev/null)
        [ -n "$_n" ] || _n=0
        _kb=$(du -sk "$p" 2>/dev/null | awk '{print $1}')
        printf '%s\t%s\t%s\n' "$d" "$_n" "${_kb:-0}"
    done
    echo "---"
    echo "还原：sh printx.sh restore <批次>"
    echo "删除：sh printx.sh purge <批次|all>"
    exit 0
    ;;
restore)
    shift
    batch="$1"
    if [ -z "$batch" ]; then
        echo "用法：sh printx.sh restore <批次>"
        exit 1
    fi
    sess="$TRASH/$batch"
    if [ ! -d "$sess" ]; then
        echo "批次不存在：$batch"
        exit 1
    fi
    if [ ! -f "$sess/manifest" ]; then
        echo "批次没有清单，无法还原"
        exit 1
    fi
    ok=0; bad=0
    TAB=$(printf '\t')
    while IFS="$TAB" read -r ts orig nm kb; do
        [ -n "$orig" ] || continue
        # 旧格式只有 3 列：落盘名就是 basename
        [ -n "$nm" ] || nm=$(basename "$orig")
        src="$sess/$nm"
        if [ ! -e "$src" ]; then
            echo "跳过（已不在回收站）：$orig"
            bad=$((bad + 1))
            continue
        fi
        dst="$orig"
        [ -e "$dst" ] && dst="$orig.restored"
        mkdir -p "$(dirname "$dst")" 2>/dev/null
        if mv "$src" "$dst" 2>/dev/null; then
            echo "已还原：$dst"
            ok=$((ok + 1))
        else
            echo "还原失败：$orig"
            bad=$((bad + 1))
        fi
    done < "$sess/manifest"
    echo "完成：成功 $ok 项，失败 $bad 项"
    [ "$bad" -eq 0 ] && rm -f "$sess/manifest" 2>/dev/null
    rmdir "$sess" 2>/dev/null
    exit 0
    ;;
purge)
    shift
    b="$1"
    if [ -z "$b" ] || [ "$b" = "all" ]; then
        rm -rf "$TRASH"/* 2>/dev/null
        echo "已清空回收站"
    elif [ -d "$TRASH/$b" ]; then
        rm -rf "$TRASH/$b" 2>/dev/null
        echo "已删除批次 $b"
    else
        echo "批次不存在：$b"
    fi
    exit 0
    ;;
esac

rotate_log

# ---------- 执行条件（省电、不打扰） ----------
# 只在真实清理（MODE=all 且非演练）时判断，dry/trim/mem 不受影响
if [ "$MODE" = "all" ] && [ "$PrintX_DryRun" != "true" ]; then
    if [ "$PrintX_OnlyCharging" = "true" ]; then
        _bst=$(dumpsys battery 2>/dev/null | awk -F': *' '/ status:/ {print $2; exit}' | tr -dc '0-9')
        # 2=充电中，5=已充满
        if [ "$_bst" != "2" ] && [ "$_bst" != "5" ]; then
            say "未在充电（status=${_bst:-未知}），跳过本轮"
            exit 0
        fi
    fi
    if [ "$PrintX_OnlyIdleScreen" = "true" ]; then
        if ! dumpsys power 2>/dev/null | grep -q "Display Power: state=OFF"; then
            say "屏幕点亮中，跳过本轮"
            exit 0
        fi
    fi
fi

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

extra_clean

# idmap 守卫：每小时顺手自愈一次（幂等，正常时只做一次计数）
if [ "$PrintX_IdmapGuard" = "true" ] && [ -f "$MODULE_PATH/printx.sh" ]; then
    sh "$MODULE_PATH/printx.sh" guard --quiet >/dev/null 2>&1
fi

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
        echo "额外缓存清理：$EXTRA_MSG"
        echo "移入回收站：$TRASHED 项 / ${TRASHKB}KB"
        echo "回收站真删：$PURGED 项 / ${PURGEKB}KB"
        echo "直接删除：${DIR} 文件夹 / ${FILE} 文件"
        echo "被跳过条目：$SKIPPED"
        echo "当前可用：$((avail / 1024))MB（已用 $(df_used_pct)%）"
    } > "$SUM_file.tmp" 2>/dev/null && mv -f "$SUM_file.tmp" "$SUM_file" 2>/dev/null
fi

exit 0
