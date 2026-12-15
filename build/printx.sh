#!/system/bin/sh
# 清理守护 — 单一总脚本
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
#   status            运行状态（命令行看）
#   action            Magisk「操作」按钮入口：跑一轮清理后回显结果
#   service           开机引导（根目录 service.sh 调用）
#   watch             crond 存活看护（常驻）
#   guard [--quiet]   idmap 守卫（幂等单次）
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
        if [ -d "$_base/printx_rubbish" ]; then
            MODULE_PATH="$_base/printx_rubbish"
            break
        fi
    done
fi
[ -z "$MODULE_PATH" ] && MODULE_PATH="/data/adb/modules/printx_rubbish"

# ---------- 扫描根（单一真源） ----------
# 所有扫描、默认配置目标、路径归属判定都只能从这两个变量派生，任何函数都不许
# 再写死绝对根，否则测试改不动也证明不了：
#   MEDIA_ROOT — 用户眼里的「0 盘」，真机 /data/media/0
#   SYS_ROOT   — 系统取证与缓存目录（/data/anr、/data/tombstones、/data/system/…）
# 测试与沙箱用 PX_MEDIA_ROOT / PX_SYS_ROOT 指到临时目录，整套行为跟着走。
# 已出过事故：扫描根写死时，沙箱跑一轮把真机 /data/tombstones 的两个 tombstone
# 搬进了临时回收站，而检测套件根本覆盖不到这些路径。
MEDIA_ROOT="${PX_MEDIA_ROOT:-/data/media/0}"
SYS_ROOT="${PX_SYS_ROOT:-}"

CONF_DIR="${PX_CONF_DIR:-$MEDIA_ROOT/Android/PrintX/清理垃圾}"
CONF_file="$CONF_DIR/配置文件.conf"
BLACK_file="$CONF_DIR/黑名单.conf"
WHITE_file="$CONF_DIR/白名单.conf"
LOG_file="$CONF_DIR/Clear.log"
TIMES_file="$CONF_DIR/Times"
SUM_file="$CONF_DIR/最近一次.txt"
GUARD_LOG="$CONF_DIR/IdmapGuard.log"
TRASH="$CONF_DIR/.trash"

# 运行时文件（锁/FIFO/pid/打点）不放 sdcard：FUSE 上被 MediaProvider 或清理流程删过，
# 真机上出现过锁目录莫名消失。默认落 /data/adb/printx_rubbish/run（ext4，root 独占）。
# 目录名必须是模块 id：骨架 R08 规定运行期产物只占 /data/adb/<id>/，
# 且 tools\verify.ps1 按 /data/adb/<id>/run/<stage>.start 判定开机段是否执行。
# 沙箱传了 PX_CONF_DIR 时跟着它走，避免和真机实例抢同一把锁。
if [ -n "${PX_RUN_DIR:-}" ]; then
    RUN_DIR="$PX_RUN_DIR"
elif [ -n "${PX_CONF_DIR:-}" ]; then
    RUN_DIR="$CONF_DIR/run"
else
    RUN_DIR="/data/adb/printx_rubbish/run"
fi

mkdir -p "$CONF_DIR" 2>/dev/null
mkdir -p "$RUN_DIR" 2>/dev/null
chmod 700 "$RUN_DIR" 2>/dev/null

# 一次性迁移：v1.8.9 之前运行期数据放在固定名 /data/adb/PrintX，不符合骨架 R08
# （运行期产物只许占 /data/adb/<id>/）。热装机不跑 customize.sh，所以这里自愈一次；
# 沙箱实例（传了 PX_RUN_DIR / PX_CONF_DIR）一律不碰真机目录。
if [ -z "${PX_RUN_DIR:-}" ] && [ -z "${PX_CONF_DIR:-}" ] && [ -d /data/adb/PrintX ]; then
    rm -rf /data/adb/PrintX 2>/dev/null
fi

say() { echo "$(date +"%Y-%m-%d %H:%M:%S") $1" >> "$LOG_file" 2>/dev/null; }

# ---------- 默认配置 ----------
if [ ! -f "$CONF_file" ]; then
cat > "$CONF_file" <<EOF
# 清理守护配置
# 作者：Delete&
# 以下选项.开启填入：true，关闭填入：false

# 是否启用空文件夹扫描（变量名沿用 PrintX_A，改名会让本项失效）
PrintX_A=true

# 空文件夹扫描目标目录（变量名沿用 PrintX_B）
PrintX_B=$MEDIA_ROOT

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

# 执行周期：hourly（每小时）/ 6h（每 6 小时）/ 12h（每 12 小时）/ daily（每天 4 点）/ 3d（每 3 天）/ weekly（每周日 4 点）
PrintX_Schedule=12h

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

# 第三方 SDK 残留扫描：游戏/广告/支付 SDK 把配置、日志、sqlite 直接写在 0 盘根目录
PrintX_SdkResidue=true

# 已知 SDK 残留目录名，逗号分隔（只认 0 盘根目录下的同名目录，值里不能有空格）
PrintX_SdkNames=fs,dsdk,ssdk,ladengsdk,ucgamesdk,lenovogamesdk,iapppay,InAppBillingLibrary,joyCache,TROZ,Mogo,wostoresecurity,FNSU,oua_classifier,yj,FishingJoy2Backup,.UTSystemConfig,.SystemConfig,.talkingdata,.umeng,.gdt,.bugly,.mob,.mogo,.ksad,.pangle,.applovin,.ironsource,.vungle,.adcolony,.adcache,.xlDownload,.quickedit,.estrongs,.DataStorage

# 哈希嵌套目录：两层 32 位 hex 目录里只塞几百字节的缓存残片（OAID 设备标识等）
PrintX_HashDir=true

# 伪装扩展名：.so 实际不是 ELF、小体积缓存文件冒用图片/库扩展名
PrintX_FakeExt=true

# 残留报告：根目录裸包名目录、卸载后遗留的 Android/data 与 Android/obb 目录
# 报告落在配置目录的 残留报告.txt
PrintX_ReportResidue=true

# 孤儿数据目录（包名已不在应用列表里）直接进回收站，不再问
# 要留某一项就在下面写包名（逗号分隔），none 表示不排除；删除仍过硬保护与白名单
PrintX_OrphanKeep=none

# 空壳目录链：0 盘根目录下一层层点进去全是空 → 整棵是残留，可清
# 一旦某层有文件，就改为逐文件判残留：全是残留才收整棵，否则整棵留下
PrintX_RootHollow=true

# 空壳目录体积上限（KB）：超过就不算空壳，避免误伤装着东西的目录
PrintX_HollowMaxKB=64

# 额外保留的根目录名，逗号分隔（值里不能有空格；系统目录已内置硬保护）
PrintX_HollowKeep=backups,Tencent,MicroMsg,WeChat,Alipay

# ---- 进程守护（原 ProcGuard 引擎，已融合进本脚本） ----
# 只读采样 /proc，按类别分级处置：内核/系统进程只记录；厂商常驻只降优先级；
# 后台应用可终止（系统会自行重启）；原生守护与失控脚本先降权再 SIGSTOP 暂停（可逆，到期自动恢复）
PrintX_PgEnable=true

# 采样间隔（秒），3–3600
PrintX_PgInterval=180

# 连续命中多少个采样窗口才处置，1–60
PrintX_PgHitWindows=2

# 命中阈值：单核占用百分比，1–400
PrintX_PgCpuPct=80

# 允许对厂商常驻做降优先级（renice 19 + 后台 cpuset）
PrintX_PgRenice=true

# 允许对原生守护/失控脚本做 SIGSTOP 暂停（到期自动解冻）
PrintX_PgFreeze=true

# 允许终止后台应用进程（前台/可见应用永远豁免）
PrintX_PgKillApp=true

# 前台/可见应用豁免线：oom_score_adj 低于此值一律不动
PrintX_PgFgAdj=300

# 演练：只记录命中，不做任何处置
PrintX_PgDryRun=false

# 同一进程每小时最多终止次数，0–100
PrintX_PgKillCap=3

# 单轮最多处置数，1–100
PrintX_PgMaxActions=5

# 冻结多少秒后自动解冻复查，10–86400
PrintX_PgFreezeTtl=900

# 守护日志上限（KB）与保留份数
PrintX_PgLogMaxKB=512
PrintX_PgLogKeep=2
EOF
fi
# ---------- 配置加载 ----------
# 逐行解析 key=value，不做 source。
# 配置文件在 0 盘（MEDIA_ROOT，用户可写），一旦某行被改坏或被人塞进命令，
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
        PrintX_TmpKeepDays PrintX_IdmapGuard PrintX_IdmapMin \
        PrintX_SdkResidue PrintX_SdkNames PrintX_HashDir PrintX_FakeExt \
        PrintX_ReportResidue PrintX_OrphanKeep \
        PrintX_RootHollow PrintX_HollowMaxKB PrintX_HollowKeep \
        PrintX_DbgResidue PrintX_DbgAge PrintX_DbgKeep \
        PrintX_PgEnable PrintX_PgInterval PrintX_PgHitWindows PrintX_PgCpuPct \
        PrintX_PgRenice PrintX_PgFreeze PrintX_PgKillApp PrintX_PgFgAdj \
        PrintX_PgDryRun PrintX_PgKillCap PrintX_PgMaxActions PrintX_PgFreezeTtl \
        PrintX_PgLogMaxKB PrintX_PgLogKeep; do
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
PrintX_B=${PrintX_B:-$MEDIA_ROOT}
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
PrintX_Schedule=${PrintX_Schedule:-12h}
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

# 第三方 SDK 残留（0 盘根目录下的游戏/广告/支付 SDK 配置与缓存）
# 名单用逗号分隔：load_conf 逐行 eval 赋值，值里带空格会被当成命令执行
PrintX_SdkResidue=${PrintX_SdkResidue:-true}
PrintX_SdkNames=${PrintX_SdkNames:-fs,dsdk,ssdk,ladengsdk,ucgamesdk,lenovogamesdk,iapppay,InAppBillingLibrary,joyCache,TROZ,Mogo,wostoresecurity,FNSU,oua_classifier,yj,FishingJoy2Backup,.UTSystemConfig,.SystemConfig,.talkingdata,.umeng,.gdt,.bugly,.mob,.mogo,.ksad,.pangle,.applovin,.ironsource,.vungle,.adcolony,.adcache,.xlDownload,.quickedit,.estrongs,.DataStorage}
PrintX_HashDir=${PrintX_HashDir:-true}
PrintX_FakeExt=${PrintX_FakeExt:-true}
PrintX_ReportResidue=${PrintX_ReportResidue:-true}
PrintX_OrphanKeep=${PrintX_OrphanKeep:-none}
PrintX_RootHollow=${PrintX_RootHollow:-true}
PrintX_HollowMaxKB=${PrintX_HollowMaxKB:-64}
PrintX_HollowKeep=${PrintX_HollowKeep:-backups,Tencent,MicroMsg,WeChat,Alipay}

# 根目录调试残留（PC 端 adb 调试产物：截屏 PNG / 界面 dump XML / NSS 证书库 DB）
# 只清 DbgAge 天前的，正在调试时刚抓的不动；DbgKeep 是按文件名排除的名单
PrintX_DbgResidue=${PrintX_DbgResidue:-true}
PrintX_DbgAge=${PrintX_DbgAge:-1}
PrintX_DbgKeep=${PrintX_DbgKeep:-none}

# 进程守护（原 ProcGuard 引擎）
PrintX_PgEnable=${PrintX_PgEnable:-true}
PrintX_PgInterval=${PrintX_PgInterval:-180}
PrintX_PgHitWindows=${PrintX_PgHitWindows:-2}
PrintX_PgCpuPct=${PrintX_PgCpuPct:-80}
PrintX_PgRenice=${PrintX_PgRenice:-true}
PrintX_PgFreeze=${PrintX_PgFreeze:-true}
PrintX_PgKillApp=${PrintX_PgKillApp:-true}
PrintX_PgFgAdj=${PrintX_PgFgAdj:-300}
PrintX_PgDryRun=${PrintX_PgDryRun:-false}
PrintX_PgKillCap=${PrintX_PgKillCap:-3}
PrintX_PgMaxActions=${PrintX_PgMaxActions:-5}
PrintX_PgFreezeTtl=${PrintX_PgFreezeTtl:-900}
PrintX_PgLogMaxKB=${PrintX_PgLogMaxKB:-512}
PrintX_PgLogKeep=${PrintX_PgLogKeep:-2}

# ---------- 定时任务：档位映射与对账 ----------
# 档位 → cron 只在这里定义一处；service 首次生成、clean 每轮复核都走它。
# 旧实现在 service 里写死 case，改完配置要等下次开机才生效，等于白改。
cron_spec_for() {
    case "${PrintX_Schedule:-12h}" in
        hourly) echo "0 * * * *" ;;
        6h)     echo "0 */6 * * *" ;;
        12h)    echo "0 */12 * * *" ;;
        daily)  echo "0 4 * * *" ;;
        3d)     echo "0 4 */3 * *" ;;
        weekly) echo "0 4 * * 0" ;;
        *)      echo "0 */12 * * *" ;;
    esac
}

sched_label() {
    case "${PrintX_Schedule:-12h}" in
        hourly) echo "每小时" ;;
        6h)     echo "每 6 小时" ;;
        12h)    echo "每 12 小时" ;;
        daily)  echo "每天 4 点" ;;
        3d)     echo "每 3 天" ;;
        weekly) echo "每周日 4 点" ;;
        *)      echo "${PrintX_Schedule}" ;;
    esac
}

apply_cron() {
    _spec=$(cron_spec_for)
    _line="$_spec /system/bin/sh $MODULE_PATH/printx.sh clean"
    mkdir -p "$MODULE_PATH/cron.d" 2>/dev/null
    if [ "$(cat "$MODULE_PATH/cron.d/root" 2>/dev/null)" = "$_line" ]; then
        return 0
    fi
    printf '%s\n' "$_line" > "$MODULE_PATH/cron.d/root" 2>/dev/null || return 1
    chmod 644 "$MODULE_PATH/cron.d/root" 2>/dev/null
}
# ---------- 子命令归一 ----------
# 未知子命令必须报错退出，绝不落进清理主流程：
# 手打错一个字（如 dyr）就静默跑一次真清理，是危险行为。
MODE="all"
case "$CMD" in
    ""|clean)   MODE="all" ;;
    dry)        PrintX_DryRun=true; MODE="all" ;;
    trim|mem|report|check|trash|restore|purge|sdk|hollow|dbg|pg|pgwatch|pg_once|pg_unfreeze) MODE="$CMD" ;;
    status|action) ;;
    *)          MODE="" ;;
esac

# 后台常驻模式（service/watch/guard/pg/pgwatch）不触碰配置文件
case "$CMD" in
    service|watch|guard|pg|pgwatch) ;;
    *) ensure_conf_keys ;;
esac
# =====================================================================
# 进程守护引擎（原 ProcGuard v0.2.4，已融合进本脚本）
# 只读采样 /proc，按类别分级处置：
#   内核/系统进程 -> 只记录；厂商常驻 -> 只降优先级；
#   后台应用     -> 可终止（系统会自行重启，风险最低）；
#   原生守护/脚本 -> 先降优先级，再 SIGSTOP 暂停（可逆，到期自动恢复）。
# 进程模型：
#   printx.sh pg     采样常驻（写 mon.pid / mon.hb）
#   printx.sh watch  总管：同时看护 crond 与 pg，心跳滞留就重拉
#   printx.sh pgwatch 反向看门狗：watch 被 OOM 杀掉时把它拉回来
# 数据目录由 RUN_DIR 派生，沙箱改 PX_RUN_DIR 时整套自动隔离。
# =====================================================================
PG_ROOT="$(dirname "$RUN_DIR")/guard"
PG_RUN="$PG_ROOT/run"
PG_STATE="$PG_ROOT/state"
PG_SAMPLES="$PG_RUN/samples"
PG_LOGD="$PG_ROOT/log"
PG_LOGF="$PG_LOGD/guard.log"
PG_FROZEN="$PG_STATE/frozen.list"

pg_bool() { case "$1" in true|1|yes|on|TRUE|True) echo 1 ;; *) echo 0 ;; esac; }

PG_ENABLE=$(pg_bool "${PrintX_PgEnable:-true}")
PG_RENICE_ON=$(pg_bool "${PrintX_PgRenice:-true}")
PG_FREEZE_ON=$(pg_bool "${PrintX_PgFreeze:-true}")
PG_KILLAPP_ON=$(pg_bool "${PrintX_PgKillApp:-true}")
PG_DRY_ON=$(pg_bool "${PrintX_PgDryRun:-false}")

pg_num_or() {
    case "$1" in
        ''|*[!0-9]*)
            case "$1" in
                -*) pg_t=${1#-}; case "$pg_t" in ''|*[!0-9]*) echo "$2"; return ;; esac ;;
                *) echo "$2"; return ;;
            esac ;;
    esac
    echo "$1"
}

# 从配置文件现读一个键（改配置后无需重启进程即可生效），读不到用默认值
pg_cfg() {
    pg_cv=$(grep "^$1=" "$CONF_file" 2>/dev/null | head -1 | cut -d= -f2)
    echo "${pg_cv:-$2}"
}

# 配置写坏（abc、80%、负数、空值）时回落默认并夹到合法区间：
# 否则 sleep 会立即返回导致监控空转烧 CPU，算术比较每轮报错。
pg_san() {
    pg_v=$(pg_num_or "$1" "$2")
    [ "$pg_v" = "$2" ] && [ "$1" != "$2" ] && : > "$PG_RUN/.cfgbad" 2>/dev/null
    [ "$pg_v" -lt "$3" ] && pg_v=$3
    [ "$pg_v" -gt "$4" ] && pg_v=$4
    echo "$pg_v"
}

PG_INTERVAL=$(pg_san "${PrintX_PgInterval:-180}" 180 3 3600)
PG_HIT=$(pg_san "${PrintX_PgHitWindows:-2}" 2 1 60)
PG_CPU=$(pg_san "${PrintX_PgCpuPct:-80}" 80 1 400)
PG_FGADJ=$(pg_san "${PrintX_PgFgAdj:-300}" 300 -1000 1000)
PG_KILLCAP=$(pg_san "${PrintX_PgKillCap:-3}" 3 0 100)
PG_MAXACT=$(pg_san "${PrintX_PgMaxActions:-5}" 5 1 100)
PG_TTL=$(pg_san "${PrintX_PgFreezeTtl:-900}" 900 10 86400)
PG_LOGKB=$(pg_san "${PrintX_PgLogMaxKB:-512}" 512 16 1048576)
PG_LOGKEEP=$(pg_san "${PrintX_PgLogKeep:-2}" 2 1 9)

PG_HZ=$(getconf CLK_TCK 2>/dev/null)
case "$PG_HZ" in ''|*[!0-9]*) PG_HZ=100 ;; esac

# 硬白名单：名字命中即永不处置（pid<=1 另判；本模块两个常驻脚本也在此列）
PG_PROTECT=" init kthreadd zygote zygote64 system_server surfaceflinger audioserver mediaserver netd vold logd kswapd0 magiskd ksud apd procguard.sh printx.sh"

pg_log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$PG_LOGF" 2>/dev/null; }
pg_num() { case "$1" in ''|*[!0-9]*) echo 0 ;; *) echo "$1" ;; esac; }

# 进程启动时刻（/proc/<pid>/stat 第 22 字段，单位 clock tick）。
# pid 会被复用：冻结表里只写 pid，到期 CONT 时可能打到同号的新进程上。
# 循环体必须用承接变量：proc 文件末行不带换行，直接拿 read 目标变量会得到空串。
pg_proc_start() {
    pg_sl=""
    while IFS= read -r pg_c; do pg_sl=$pg_c; done 2>/dev/null < "/proc/$1/stat"
    [ -n "$pg_sl" ] || { echo 0; return; }
    set -- ${pg_sl##*\) }
    echo "$(pg_num "${20}")"
}

pg_proc_uid() {
    pg_ul=""
    while IFS= read -r pg_ul; do
        case "$pg_ul" in
            Uid:*) set -- $pg_ul; echo "$(pg_num "$2")"; return ;;
        esac
    done 2>/dev/null < "/proc/$1/status"
    echo 99999
}

PG_LASTROT=0
PG_SWEEPS=0
pg_rot() {
    pg_now=$(date +%s)
    [ $((pg_now - $PG_LASTROT)) -lt 30 ] && return
    PG_LASTROT=$pg_now
    [ -f "$PG_LOGF" ] || return
    pg_sz=$(wc -c < "$PG_LOGF" 2>/dev/null)
    pg_sz=$(pg_num "$pg_sz")
    [ "$pg_sz" -gt $(( $PG_LOGKB * 1024 )) ] || return
    pg_i=$PG_LOGKEEP
    while [ "$pg_i" -gt 1 ]; do
        [ -f "$PG_LOGF.$((pg_i - 1))" ] && mv -f "$PG_LOGF.$((pg_i - 1))" "$PG_LOGF.$pg_i"
        pg_i=$((pg_i - 1))
    done
    mv -f "$PG_LOGF" "$PG_LOGF.1"
    : > "$PG_LOGF"
}

pg_protected() { case " $PG_PROTECT " in *" $1 "*) return 0 ;; esac; return 1; }
pg_sys_path() { case "$1" in /system/*|/system_ext/*|/vendor/*|/product/*|/odm/*|/apex/*|/sbin/*) return 0 ;; esac; return 1; }
pg_vendor() { case "$1" in *oplus*|*coloros*|*oppo*|*realme*|*oneplus*|*vivo*|*bbk*|*xiaomi*|*miui*|*qualcomm*|*qti*|*perfd*|*thermal*|*sensors*) return 0 ;; esac; return 1; }
# 解释器本体在 /system/bin 下，但跑的是 /data 里的脚本；root 的失控 sh 循环必须能抓
pg_shell_exe() { case "$1" in */sh|*/ash|*/dash|*/mksh|*/busybox|*/toybox) return 0 ;; esac; return 1; }

pg_renice() {
    renice -n 19 -p "$1" >/dev/null 2>&1 || renice 19 -p "$1" >/dev/null 2>&1
    [ -w /dev/cpuset/background/tasks ] && echo "$1" > /dev/cpuset/background/tasks 2>/dev/null
    return 0
}

# 用 SIGSTOP 代替 cgroup 冻结：同语义、可逆、全平台可用
# （实测 ColorOS 的 /dev/freezer 只进 FREEZING 不真正停机）
pg_freeze() { kill -STOP "$1" 2>/dev/null || return 1; return 0; }
pg_unfreeze_pid() { kill -CONT "$1" 2>/dev/null; return 0; }

pg_unfreeze_all() {
    [ -f "$PG_FROZEN" ] || return 0
    while read -r pg_fp pg_fs pg_fe; do
        [ -n "$pg_fp" ] || continue
        if [ -n "$pg_fs" ] && [ "$pg_fs" != "0" ] && [ "$(pg_proc_start "$pg_fp")" != "$pg_fs" ]; then
            pg_log "UNFREEZE pid=$pg_fp 原因=批量解冻但 pid 已复用，跳过"
            continue
        fi
        pg_unfreeze_pid "$pg_fp" && pg_log "UNFREEZE pid=$pg_fp 原因=批量解冻"
    done < "$PG_FROZEN"
    : > "$PG_FROZEN"
}

# 同一进程每小时终止次数上限 + 全局风暴保护
pg_kill_guard() {
    pg_key="$PG_STATE/kc.$(printf %s "$1" | tr -c 'A-Za-z0-9._-' '_')"
    pg_n=0
    if [ -f "$pg_key" ]; then
        while read -r pg_t2; do
            pg_t2=$(pg_num "$pg_t2")
            [ "$pg_t2" -gt 0 ] && [ $((PG_NOW - pg_t2)) -lt 3600 ] && pg_n=$((pg_n + 1))
        done < "$pg_key"
    fi
    [ "$pg_n" -ge "$PG_KILLCAP" ] && return 1
    echo "$PG_NOW" >> "$pg_key"
    echo "$PG_NOW" >> "$PG_STATE/kills.hist"
    pg_kn=0
    while read -r pg_t3; do
        pg_t3=$(pg_num "$pg_t3")
        [ "$pg_t3" -gt 0 ] && [ $((PG_NOW - pg_t3)) -lt 600 ] && pg_kn=$((pg_kn + 1))
    done < "$PG_STATE/kills.hist"
    if [ "$pg_kn" -ge 8 ]; then
        echo $((PG_NOW + 600)) > "$PG_RUN/observe"
        pg_log "GUARD 终止过于频繁($pg_kn/10min)，进入观察模式 10 分钟"
    fi
    [ "$pg_kn" -gt 200 ] && tail -n 100 "$PG_STATE/kills.hist" > "$PG_STATE/kills.tmp" && mv -f "$PG_STATE/kills.tmp" "$PG_STATE/kills.hist"
    return 0
}

# 前台判定第二道：候选进程的 UID 是否出现在 top-app cpuset 里。
# 读一个文件比几次 UID 就够，全程零 fork；早前用 dumpsys 取包名单次可达数百毫秒，
# 一旦触发就把整轮扫描拖慢，心跳滞后会被看护误判成"卡死"而重拉。
pg_fg_uid_match() {
    pg_fu=$1
    case "$pg_fu" in ''|*[!0-9]*) return 1 ;; esac
    [ -r /dev/cpuset/top-app/tasks ] || return 1
    while read -r pg_fp2; do
        case "$pg_fp2" in ''|*[!0-9]*) continue ;; esac
        [ "$(pg_proc_uid "$pg_fp2")" = "$pg_fu" ] && return 0
    done < /dev/cpuset/top-app/tasks
    return 1
}

# 模块域判定：exe / cwd / 命令行任一指到 /data/adb/modules/ 即视为其它模块的进程，
# 一律只记录不动手，避免一个模块把另一个模块的服务冻死。
pg_module_proc() {
    pg_mp=$1
    for pg_mf in exe cwd; do
        pg_mt=$(readlink "/proc/$pg_mp/$pg_mf" 2>/dev/null)
        case "$pg_mt" in /data/adb/modules/*) return 0 ;; esac
    done
    pg_mc=""
    while IFS= read -r pg_ml; do pg_mc="$pg_mc $pg_ml"; done 2>/dev/null < "/proc/$pg_mp/cmdline"
    case "$pg_mc" in *"/data/adb/modules/"*) return 0 ;; esac
    return 1
}

# 放行日志限流：同一 pid 30 分钟只记一条，避免前台一直占用时刷屏
pg_fg_record() {
    pg_rf="$PG_STATE/fgk.$1"
    pg_rl=0
    [ -f "$pg_rf" ] && pg_rl=$(pg_num "$(cat "$pg_rf" 2>/dev/null)")
    [ $((PG_NOW - pg_rl)) -lt 1800 ] && return 0
    echo "$PG_NOW" > "$pg_rf"
    pg_log "RECORD pid=$1 comm=$2 cpu=${3}% class=app $4，放行不处置"
}

pg_act() {
    pg_a_pid=$1; pg_a_cls=$2; pg_a_comm=$3; pg_a_pct=$4; pg_a_stage=$5

    if pg_module_proc "$pg_a_pid"; then
        pg_mk="$PG_STATE/modk.$pg_a_pid"
        pg_last=0
        [ -f "$pg_mk" ] && pg_last=$(pg_num "$(cat "$pg_mk" 2>/dev/null)")
        if [ $((PG_NOW - pg_last)) -ge 3600 ]; then
            pg_log "RECORD pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=$pg_a_cls 模块域进程(/data/adb/modules)，跳过处置"
            echo "$PG_NOW" > "$pg_mk"
        fi
        return 0
    fi

    case "$pg_a_cls" in
        sys|kernel)
            pg_mk="$PG_STATE/notice.$pg_a_pid"
            pg_last=0
            [ -f "$pg_mk" ] && pg_last=$(pg_num "$(cat "$pg_mk" 2>/dev/null)")
            [ $((PG_NOW - pg_last)) -lt 3600 ] && return 0
            pg_log "RECORD pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=$pg_a_cls 系统/内核进程，仅记录不处置"
            echo "$PG_NOW" > "$pg_mk"
            return 0
            ;;
    esac

    if [ "$PG_DRY_ON" -eq 1 ]; then
        pg_log "DRY pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=$pg_a_cls stage=$pg_a_stage 命中，未实际处置"
        return 0
    fi

    case "$pg_a_cls" in
        vendor)
            [ "$PG_RENICE_ON" -eq 1 ] || return 0
            pg_renice "$pg_a_pid"
            pg_log "RENICE pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=vendor 降优先级(不冻结)"
            ;;
        app)
            [ "$PG_KILLAPP_ON" -eq 1 ] || return 0
            # 前台豁免第一道：oom_score_adj 说明进程正被用户看见/使用，绝不动手
            # 前台 0、可见 100、可感知 200；后台应用通常在 700-999，界线清晰
            pg_adj=$(pg_num "$(cat "/proc/$pg_a_pid/oom_score_adj" 2>/dev/null)")
            if [ "$pg_adj" -lt "$PG_FGADJ" ]; then
                pg_fg_record "$pg_a_pid" "$pg_a_comm" "$pg_a_pct" "前台/可见应用(adj=$pg_adj)"
                return 0
            fi
            # systemui / 桌面 / 输入法等被终止会直接影响使用感，只降权
            pg_acl=""
            while IFS= read -r pg_acl; do break; done 2>/dev/null < "/proc/$pg_a_pid/cmdline"
            case "$pg_acl" in
                *systemui*|*launcher*|*inputmethod*|*android.process.acore*)
                    pg_renice "$pg_a_pid"
                    pg_log "RENICE pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=app 命中豁免项($pg_acl)，仅降优先级"
                    return 0
                    ;;
            esac
            if pg_fg_uid_match "$(pg_proc_uid "$pg_a_pid")"; then
                pg_fg_record "$pg_a_pid" "$pg_a_comm" "$pg_a_pct" "属于前台应用(uid=$(pg_proc_uid "$pg_a_pid"), top-app)"
                return 0
            fi
            if pg_kill_guard "$pg_a_comm"; then
                kill -9 "$pg_a_pid" 2>/dev/null
                pg_log "KILL pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=app adj=$pg_adj 后台应用空转，系统会自行重启"
            else
                pg_log "SKIP pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=app 已达每小时终止上限，本次不动"
            fi
            ;;
        native)
            if [ "$pg_a_stage" -lt 1 ]; then
                pg_renice "$pg_a_pid"
                pg_log "RENICE pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=native 第一档：降优先级"
                echo 1
                return 0
            fi
            if [ "$PG_FREEZE_ON" -eq 1 ]; then
                pg_st=$(pg_proc_start "$pg_a_pid")
                if pg_freeze "$pg_a_pid"; then
                    echo "$pg_a_pid $pg_st $PG_NOW" >> "$PG_FROZEN"
                    [ -f "$PG_STATE/repeat.$pg_a_pid" ] && pg_extra=" 反复触发" || pg_extra=""
                    pg_log "STOP pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% class=native 第二档：SIGSTOP 暂停(可逆)$pg_extra"
                    echo 2
                    return 0
                fi
                pg_log "FAIL pid=$pg_a_pid comm=$pg_a_comm cpu=${pg_a_pct}% 冻结不可用，保持降权并记录"
            fi
            ;;
    esac
    echo "$pg_a_stage"
}

pg_frozen_ttl() {
    [ -s "$PG_FROZEN" ] || return 0
    : > "$PG_FROZEN.new"
    while read -r pg_fp pg_fs pg_fe; do
        pg_fp=$(pg_num "$pg_fp"); pg_fs=$(pg_num "$pg_fs"); pg_fe=$(pg_num "$pg_fe")
        [ "$pg_fp" -le 1 ] && continue
        if ! kill -0 "$pg_fp" 2>/dev/null; then continue; fi
        # pid 复用：号还在、启动时刻对不上，说明当初那个进程早没了。
        # 这时绝不能 CONT（会打到同号的新进程上），直接从表里划掉。
        if [ "$pg_fs" != "0" ] && [ "$(pg_proc_start "$pg_fp")" != "$pg_fs" ]; then
            pg_log "UNFREEZE pid=$pg_fp 原因=pid 已被复用(启动时刻不符)，不动手，直接出表"
            continue
        fi
        # 冻结时间落在未来（时钟回拨）时按超时处理，避免永久暂停
        if [ "$pg_fe" -gt $((PG_NOW + 120)) ]; then
            pg_unfreeze_pid "$pg_fp" && pg_log "UNFREEZE pid=$pg_fp 原因=冻结时间异常(时钟回拨)，立即恢复"
            continue
        fi
        if [ $((PG_NOW - pg_fe)) -ge "$PG_TTL" ]; then
            if pg_unfreeze_pid "$pg_fp"; then
                pg_log "UNFREEZE pid=$pg_fp 原因=冻结超时复查(${PG_TTL}s)"
                touch "$PG_STATE/repeat.$pg_fp"
            fi
        else
            echo "$pg_fp $pg_fs $pg_fe" >> "$PG_FROZEN.new"
        fi
    done < "$PG_FROZEN"
    if cmp -s "$PG_FROZEN.new" "$PG_FROZEN"; then
        rm -f "$PG_FROZEN.new"
    else
        mv -f "$PG_FROZEN.new" "$PG_FROZEN"
    fi
}

# 清理已消失进程的采样基线：按存活判定，不受 pid 复用与时间阈值影响
pg_prune() {
    for pg_ps in "$PG_SAMPLES"/*; do
        [ -f "$pg_ps" ] || continue
        pg_pp=${pg_ps##*/}
        case "$pg_pp" in ''|*[!0-9]*) rm -f "$pg_ps"; continue ;; esac
        [ -e "/proc/$pg_pp" ] || rm -f "$pg_ps"
    done
    for pg_fg in "$PG_STATE"/fgk.*; do
        [ -f "$pg_fg" ] || continue
        pg_fp3=${pg_fg##*/fgk.}
        case "$pg_fp3" in ''|*[!0-9]*) rm -f "$pg_fg"; continue ;; esac
        [ -e "/proc/$pg_fp3" ] || rm -f "$pg_fg"
    done
}

pg_scan() {
    PG_NOW=$(date +%s)
    [ -d "$PG_RUN" ] || mkdir -p "$PG_RUN" 2>/dev/null
    [ -d "$PG_STATE" ] || mkdir -p "$PG_STATE" 2>/dev/null
    [ -d "$PG_SAMPLES" ] || mkdir -p "$PG_SAMPLES" 2>/dev/null
    pg_rot
    pg_frozen_ttl

    pg_observing=0
    if [ -f "$PG_RUN/observe" ]; then
        pg_ou=$(pg_num "$(cat "$PG_RUN/observe" 2>/dev/null)")
        [ "$PG_NOW" -lt "$pg_ou" ] && pg_observing=1
    fi

    pg_acted=0
    for pg_d in /proc/[0-9]*; do
        pg_pid=${pg_d#/proc/}
        case "$pg_pid" in ''|*[!0-9]*) continue ;; esac
        [ "$pg_pid" = "$$" ] && continue
        [ "$pg_pid" = "$PPID" ] && continue
        [ "$pg_pid" -le 1 ] && continue

        pg_stat=""
        while IFS= read -r pg_l; do pg_stat=$pg_l; done 2>/dev/null < "/proc/$pg_pid/stat"
        [ -n "$pg_stat" ] || continue
        pg_rest=${pg_stat##*\) }
        [ -n "$pg_rest" ] || continue

        set -- $pg_rest
        pg_ppid=$2; pg_ut=${12}; pg_st2=${13}
        case "$pg_ut" in ''|*[!0-9]*) continue ;; esac
        case "$pg_st2" in ''|*[!0-9]*) continue ;; esac
        case "$pg_ppid" in ''|*[!0-9]*) pg_ppid=0 ;; esac
        # kthreadd 子进程都是内核线程，不可控也无需管
        [ "$pg_ppid" = "2" ] && continue

        pg_sf="$PG_SAMPLES/$pg_pid"
        # 首次见到该进程只存基线，避免把历史累计 CPU 时间当成瞬时占用
        if [ ! -f "$pg_sf" ]; then
            echo "$pg_ut $pg_st2 0 0 $PG_NOW" > "$pg_sf"
            continue
        fi
        pg_put=0; pg_ph=0; pg_hits=0; pg_stage=0; pg_pts=0
        read -r pg_put pg_ph pg_hits pg_stage pg_pts < "$pg_sf" 2>/dev/null
        case "$pg_put" in ''|*[!0-9]*) pg_put=0 ;; esac
        case "$pg_ph" in ''|*[!0-9]*) pg_ph=0 ;; esac
        case "$pg_hits" in ''|*[!0-9]*) pg_hits=0 ;; esac
        case "$pg_stage" in ''|*[!0-9]*) pg_stage=0 ;; esac
        case "$pg_pts" in ''|*[!0-9]*) pg_pts=0 ;; esac
        if [ "$pg_pts" -le 0 ]; then
            echo "$pg_ut $pg_st2 0 0 $PG_NOW" > "$pg_sf"
            continue
        fi
        pg_el=$((PG_NOW - pg_pts))
        [ "$pg_el" -lt 1 ] && pg_el=1

        pg_du=$((pg_ut - pg_put)); [ "$pg_du" -lt 0 ] && pg_du=0
        pg_ds=$((pg_st2 - pg_ph)); [ "$pg_ds" -lt 0 ] && pg_ds=0
        # pid 复用或重启后计数归零：清掉旧状态，避免误判成"持续命中"
        [ "$pg_ut" -lt "$pg_put" ] && { pg_hits=0; pg_stage=0; }
        # 用真实经过时间归一化，扫描自身耗时不参与误算
        pg_pct=$(( (pg_du + pg_ds) * 100 / (pg_el * PG_HZ) ))

        # 冷进程到此结束：不读 comm/uid/exe，不做任何 fork
        if [ "$pg_pct" -lt "$PG_CPU" ]; then
            # 只是暂时回落不清档位，真正哑火(pct<10)才衰减回 0
            [ "$pg_pct" -lt 10 ] && pg_stage=0
            if [ "$pg_du" -gt 0 ] || [ "$pg_ds" -gt 0 ] || [ "$pg_stage" -gt 0 ]; then
                echo "$pg_ut $pg_st2 0 $pg_stage $PG_NOW" > "$pg_sf"
            fi
            continue
        fi

        pg_hits=$((pg_hits + 1))

        pg_comm=""
        while IFS= read -r pg_cl; do pg_comm=$pg_cl; done 2>/dev/null < "/proc/$pg_pid/comm"
        if pg_protected "$pg_comm"; then
            echo "$pg_ut $pg_st2 0 $pg_stage $PG_NOW" > "$pg_sf"
            continue
        fi

        pg_uid=""
        while IFS= read -r pg_sl2; do
            case "$pg_sl2" in
                Uid:*) set -- $pg_sl2; pg_uid=$2; break ;;
            esac
        done 2>/dev/null < "/proc/$pg_pid/status"
        case "$pg_uid" in ''|*[!0-9]*) pg_uid=99999 ;; esac

        if [ "$pg_uid" -ge 10000 ]; then
            pg_cls=app
        else
            # 非 app 不再一刀切当"厂商常驻只记录"：uid 2000(shell)/1000(system) 下
            # 跑的失控脚本原来会永远落进 sys，等于永不处置。这里按 exe 判。
            if [ ! -e "/proc/$pg_pid/exe" ]; then
                echo "$pg_ut $pg_st2 0 $pg_stage $PG_NOW" > "$pg_sf"
                continue
            fi
            pg_exe=$(readlink "/proc/$pg_pid/exe" 2>/dev/null)
            case "$pg_exe" in *procguard*|*printx*) echo "$pg_ut $pg_st2 0 $pg_stage $PG_NOW" > "$pg_sf"; continue ;; esac
            if [ -z "$pg_exe" ]; then
                pg_cls=kernel
            elif pg_shell_exe "$pg_exe"; then
                pg_cls=native
            elif pg_sys_path "$pg_exe"; then
                if pg_vendor "$pg_comm"; then pg_cls=vendor; else pg_cls=sys; fi
            elif pg_vendor "$pg_comm" || pg_vendor "$pg_exe"; then
                pg_cls=vendor
            else
                pg_cls=native
            fi
        fi

        if [ "$PG_ENABLE" -eq 1 ] && [ "$pg_observing" -eq 0 ] && [ "$pg_hits" -ge "$PG_HIT" ]; then
            if [ "$pg_acted" -lt "$PG_MAXACT" ]; then
                pg_new=$(pg_act "$pg_pid" "$pg_cls" "$pg_comm" "$pg_pct" "$pg_stage")
                case "$pg_new" in
                    ''|*[!0-9]*) ;;
                    *) pg_stage=$pg_new ;;
                esac
                pg_hits=0
                pg_acted=$((pg_acted + 1))
            fi
        fi

        echo "$pg_ut $pg_st2 $pg_hits $pg_stage $PG_NOW" > "$pg_sf"
    done

    PG_SWEEPS=$((PG_SWEEPS + 1))
    if [ "$PG_SWEEPS" -ge 6 ]; then
        PG_SWEEPS=0
        pg_prune
    fi
    echo "$PG_NOW" > "$PG_RUN/mon.hb"
}

pg_run_loop() {
    mkdir -p "$PG_RUN" "$PG_STATE" "$PG_SAMPLES" "$PG_LOGD" 2>/dev/null
    echo $$ > "$PG_RUN/mon.pid"
    pg_log "START pid=$$ interval=${PG_INTERVAL}s threshold=${PG_CPU}% hz=$PG_HZ"
    if [ -f "$PG_RUN/.cfgbad" ]; then
        rm -f "$PG_RUN/.cfgbad"
        pg_log "CFG 配置项存在非法值，已回落默认并夹到合法区间（interval=${PG_INTERVAL}s threshold=${PG_CPU}% hit=${PG_HIT} ttl=${PG_TTL}s）"
    fi
    while true; do
        [ -f "$PG_RUN/stopped" ] && { pg_log "STOP 收到停止标记"; break; }
        # 每轮从配置文件重读关键参数：改间隔/阈值后下一轮即生效，不必重启采样进程，
        # 也避免 watch 按旧阈值把新间隔的正常心跳判成滞留。
        PG_INTERVAL=$(pg_san "$(pg_cfg PrintX_PgInterval 180)" 180 3 3600)
        PG_CPU=$(pg_san "$(pg_cfg PrintX_PgCpuPct 80)" 80 1 400)
        PG_HIT=$(pg_san "$(pg_cfg PrintX_PgHitWindows 2)" 2 1 60)
        # 存活由 watch 负责：心跳滞留会被判死重拉，卸载时按命令行收人。
        # 这里不做父进程自毁判定——引导壳跑完就退出，拿它当父亲会把刚起的采样立刻打死。
        pg_scan
        sleep "$PG_INTERVAL"
    done
    rm -f "$PG_RUN/mon.pid"
    pg_log "EXIT 监控退出"
}

# 一次性诊断：按累计 CPU 时间排前 N 名，只读不动手
pg_once() {
    PG_NOW=$(date +%s)
    pg_lim=${2:-25}
    case "$pg_lim" in ''|*[!0-9]*) pg_lim=25 ;; esac
    echo "PID      UID    CPU_TICKS  CLASS    COMM"
    for pg_d in /proc/[0-9]*; do
        pg_pid=${pg_d#/proc/}
        case "$pg_pid" in ''|*[!0-9]*) continue ;; esac
        [ "$pg_pid" = "$$" ] && continue
        [ "$pg_pid" -le 1 ] && continue
        pg_stat=""
        while IFS= read -r pg_l; do pg_stat=$pg_l; done 2>/dev/null < "/proc/$pg_pid/stat"
        [ -n "$pg_stat" ] || continue
        pg_comm=""
        while IFS= read -r pg_cl; do pg_comm=$pg_cl; done 2>/dev/null < "/proc/$pg_pid/comm"
        pg_rest=${pg_stat##*\) }
        set -- $pg_rest
        pg_ppid=$2; pg_ut=$(pg_num "${12}"); pg_st2=$(pg_num "${13}")
        pg_total=$(( (pg_ut + pg_st2) * 10 / PG_HZ ))
        pg_uid=$(pg_num "$(stat -c %u "/proc/$pg_pid" 2>/dev/null)")
        pg_exe=$(readlink "/proc/$pg_pid/exe" 2>/dev/null)
        if [ "$pg_uid" -ge 10000 ]; then pg_cls=app
        elif [ -z "$pg_exe" ] || [ "$pg_ppid" = "2" ]; then pg_cls=kernel
        elif [ "$pg_uid" = "0" ] && pg_shell_exe "$pg_exe"; then pg_cls=native
        elif pg_sys_path "$pg_exe"; then pg_cls=sys
        elif pg_vendor "$pg_comm" || pg_vendor "$pg_exe"; then pg_cls=vendor
        else pg_cls=native; fi
        printf "%-8s %-6s %-10s %-8s %s\n" "$pg_pid" "$pg_uid" "$pg_total" "$pg_cls" "$pg_comm"
    done | sort -k3 -nr | head -n "$pg_lim"
}

# =====================================================================
# service —— 开机引导（由模块根目录 service.sh 调用）
# =====================================================================
if [ "$CMD" = "service" ]; then

    while [ "$(getprop sys.boot_completed)" != "1" ]; do
        sleep 3
    done
    sleep 5

    # 单实例：两个引导并发跑会互相踩——一个正在建锁、另一个判断已有锁，
    # 结果锁被误删（真机 14:25:38 出现过 reacquire）；两个还会各起一个 crond。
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

    # 起进程守护采样（幂等：pid 文件指向的采样进程还活着就不重复起）
    # 沙箱模式（PX_MODULE_PATH）不启动，避免污染用例计数；总开关关闭时也不起。
    start_pg() {
        [ "$PG_ENABLE" -eq 1 ] || return 0
        [ -z "${PX_MODULE_PATH:-}" ] || return 0
        _pp=$(cat "$PG_RUN/mon.pid" 2>/dev/null)
        if [ -n "$_pp" ] && [ -d "/proc/$_pp" ] && [ "$_pp" != "$$" ] && [ "$_pp" != "$PPID" ]; then
            # 只认命令行确实是采样进程的：pid 复用会把无关进程当成已在跑
            if tr '\0' ' ' < "/proc/$_pp/cmdline" 2>/dev/null | grep -q "printx.sh pg "; then
                return 0
            fi
        fi
        rm -f "$PG_RUN/mon.pid" 2>/dev/null
        mkdir -p "$PG_RUN" "$PG_STATE" "$PG_SAMPLES" "$PG_LOGD" 2>/dev/null
        rm -f "$PG_RUN/stopped" 2>/dev/null
        MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
            nohup sh "$MODULE_PATH/printx.sh" pg >> "$PG_LOGD/monitor.out" 2>&1 &
    }

    # 反向看门狗：watch 被 OOM 杀掉后 Magisk 不会再拉，模块会静默到重启
    start_pgwatch() {
        [ -z "${PX_MODULE_PATH:-}" ] || return 0
        _pw=$(cat "$RUN_DIR/pgwatch.pid" 2>/dev/null)
        if [ -n "$_pw" ] && [ -d "/proc/$_pw" ] && [ "$_pw" != "$$" ] && [ "$_pw" != "$PPID" ]; then
            if tr '\0' ' ' < "/proc/$_pw/cmdline" 2>/dev/null | grep -q "printx.sh pgwatch"; then
                return 0
            fi
        fi
        rm -f "$RUN_DIR/pgwatch.pid" 2>/dev/null
        MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
            setsid sh "$MODULE_PATH/printx.sh" pgwatch >/dev/null 2>&1 &
    }

    # 抢不到 service.lock 时不能整体退出：持锁者可能卡住或正在换版本，
    # 直接 exit 会让 crond 与看护长期缺失、定时清理静默失效。
    # 这里只做幂等兜底：缺 crond 补 crond、缺看护补看护，不碰监听与共享文件。
    if [ "$SVC_OWNER" != "1" ]; then
        start_crond
        start_watch
        start_pg
        start_pgwatch
        exit 0
    fi

    # 清理旧版拆分布局留下的脚本：合并成 printx.sh 后它们已无引用，
    # 留着会被旧的 cron.d/root 或残留进程继续拉起，造成两套逻辑同时跑。
    rm -f "$MODULE_PATH/PrintX.sh" "$MODULE_PATH/repo-key.sh" \
          "$MODULE_PATH/crond_watch.sh" "$MODULE_PATH/idmap_guard.sh" 2>/dev/null

    # cron 表达式必须按真实模块根和配置生成：路径写死 /data/adb/modules 时，
    # KernelSU/APatch 上定时任务会静默失效
    apply_cron
    chmod 755 "$MODULE_PATH/printx.sh" "$MODULE_PATH/service.sh" "$MODULE_PATH/action.sh" 2>/dev/null

    # 停掉本模块旧的 crond（停完等一下再起，避免 ps 还看得到旧进程导致 start_crond 跳过）
    for pid in $(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}'); do
        kill "$pid" 2>/dev/null
    done
    # 换版本时旧的采样进程还在跑旧逻辑，标记停掉由 start_pg 起新的
    if [ -f "$PG_RUN/mon.pid" ]; then
        _old_pg=$(cat "$PG_RUN/mon.pid" 2>/dev/null)
        case "$_old_pg" in
            ''|*[!0-9]*) ;;
            *)
                if kill -0 "$_old_pg" 2>/dev/null && tr '\0' ' ' < "/proc/$_old_pg/cmdline" 2>/dev/null | grep -q "printx.sh pg "; then
                    kill "$_old_pg" 2>/dev/null
                fi
                ;;
        esac
    fi
    sleep 1

    start_crond
    start_watch
    start_pg
    start_pgwatch

    # idmap 守卫：/data/resource-cache 被清空会让 zygote SIGABRT、所有新应用起不来。
    # 后台跑，幂等，数量正常时只做一次计数就退出，不拖慢开机。
    (sh "$MODULE_PATH/printx.sh" guard --quiet >/dev/null 2>&1 &)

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
    # 没有 crond 不能整体退出：进程守护的采样进程仍然需要人看护
    [ -n "$CROND_BIN" ] || miss_log "未找到可用 crond，定时清理未启动（看护继续守采样进程）"


    # 单实例：已有别的看护在跑就退出。
    # 引导里的 pid 判定可能因会话重启/重复触发失效，看护自己再兜一层。
    _wpid=$(cat "$RUN_DIR/crond_watch.pid" 2>/dev/null)
    if [ -n "$_wpid" ] && [ "$_wpid" != "$$" ] && [ -d "/proc/$_wpid" ] \
        && tr '\0' ' ' < "/proc/$_wpid/cmdline" 2>/dev/null | grep -q "printx.sh watch"; then
        exit 0
    fi

    echo $$ > "$RUN_DIR/crond_watch.pid" 2>/dev/null

    # 内存看护：crond 是常驻进程，异常时 RSS 会一路涨，正常只有 1MB 上下。
    # 超过 64MB 判跑飞，直接重起，别等它把系统内存拖死。
    # 同一循环里兼看采样进程：存活 + 心跳年龄（进程在但不干活要按心跳判，光判存活会漏）。
    WATCH_RSS_MAX=65536
    while [ -d "$MODULE_PATH" ]; do
        # 心跳滞留阈值以配置文件为唯一真源，每轮重读。
        # 只在启动时算一次会留下旧间隔：改配置后 watch 内存里还是旧值，
        # 新的采样进程按新间隔跳心跳，会被它按旧阈值判成"滞留"并反复误杀（实测 106s>50 触发）。
        _pgi=$(grep '^PrintX_PgInterval=' "$CONF_file" 2>/dev/null | head -1 | cut -d= -f2)
        case "$_pgi" in ''|*[!0-9]*) _pgi=$PG_INTERVAL ;; esac
        PG_HB_STALE=$((_pgi * 3 + 20))
        if [ -n "$CROND_BIN" ]; then
            _cp=$(ps -A -o pid,args 2>/dev/null | grep "crond -c $MODULE_PATH/cron.d" | grep -v grep | awk '{print $1}' | head -1)
            if [ -z "$_cp" ]; then
                if [ -n "$CROND_APPLET" ]; then
                    nohup "$CROND_BIN" "$CROND_APPLET" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
                else
                    nohup "$CROND_BIN" -c "$MODULE_PATH/cron.d" >/dev/null 2>&1 &
                fi
                miss_log "crond 不在，已由看护重起"
            else
                _rss=$(awk '/^VmRSS:/ {print $2}' "/proc/$_cp/status" 2>/dev/null)
                if [ -n "$_rss" ] && [ "$_rss" -gt "$WATCH_RSS_MAX" ]; then
                    kill "$_cp" 2>/dev/null
                    sleep 1
                    miss_log "crond 占用 ${_rss}KB 超限（>${WATCH_RSS_MAX}KB），已重起"
                fi
            fi
        fi

        if [ "$PG_ENABLE" -eq 1 ]; then
            _gp=$(cat "$PG_RUN/mon.pid" 2>/dev/null)
            _gneed=1
            case "$_gp" in
                ''|*[!0-9]*) ;;
                *)
                    if kill -0 "$_gp" 2>/dev/null && tr '\0' ' ' < "/proc/$_gp/cmdline" 2>/dev/null | grep -q "printx.sh pg "; then
                        _gneed=0
                        if [ -f "$PG_RUN/mon.hb" ]; then
                            _ghb=$(cat "$PG_RUN/mon.hb" 2>/dev/null)
                            case "$_ghb" in ''|*[!0-9]*) _ghb=0 ;; esac
                            if [ "$_ghb" -gt 0 ] && [ $(( $(date +%s) - _ghb )) -gt "$PG_HB_STALE" ]; then
                                # 息屏深度挂起时 watch 和 pg 一起被冻结，sleep 被拉长而墙钟照走，
                                # 单轮判定会把"两边一起睡了"当成"pg 卡死"。
                                # 记下首次超阈值的时刻，必须跨过两个完整采样周期还超阈值才动手：
                                # 唤醒后 pg 至少要跑一轮才能刷新心跳，这个窗口足够，真卡死也一定触发。
                                _gsince=$(cat "$PG_RUN/hbstale.since" 2>/dev/null)
                                case "$_gsince" in ''|*[!0-9]*) _gsince=0 ;; esac
                                _gn=$(date +%s)
                                if [ "$_gsince" -eq 0 ]; then
                                    echo "$_gn" > "$PG_RUN/hbstale.since" 2>/dev/null
                                    pg_log "WATCH 心跳滞留 $(( _gn - _ghb ))s(>${PG_HB_STALE})，首轮只记录（深度休眠可能），待跨 ${_pgi}x2 秒复核"
                                elif [ $((_gn - _gsince)) -ge $((_pgi * 2)) ]; then
                                    kill -9 "$_gp" 2>/dev/null
                                    rm -f "$PG_RUN/mon.pid" "$PG_RUN/hbstale.since"
                                    pg_log "WATCH 采样进程心跳滞留 $(( _gn - _ghb ))s(>${PG_HB_STALE})，已跨 $((_gn - _gsince))s 仍未刷新，判死重拉"
                                    _gneed=1
                                fi
                            else
                                rm -f "$PG_RUN/hbstale.since" 2>/dev/null
                            fi
                        fi
                    fi
                    ;;
            esac
            if [ "$_gneed" -eq 1 ]; then
                rm -f "$PG_RUN/mon.pid" 2>/dev/null
                mkdir -p "$PG_RUN" "$PG_STATE" "$PG_SAMPLES" "$PG_LOGD" 2>/dev/null
                MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
                    nohup sh "$MODULE_PATH/printx.sh" pg >> "$PG_LOGD/monitor.out" 2>&1 &
                pg_log "WATCH 采样进程不在，已重拉"
            fi
        fi
        sleep 60
    done
    exit 0
fi

# =====================================================================
# pgwatch —— 反向看门狗
# watch 被 OOM/第三方清理器 SIGKILL 后 Magisk 不会再拉，模块会一直静默到重启。
# 这里每 15 秒确认一次 watch 的命令行还在，失联就 setsid 重拉。
# =====================================================================
if [ "$CMD" = "pgwatch" ]; then
    [ -z "${PX_MODULE_PATH:-}" ] || exit 0
    _gpw=$(cat "$RUN_DIR/pgwatch.pid" 2>/dev/null)
    if [ -n "$_gpw" ] && [ "$_gpw" != "$$" ] && [ -d "/proc/$_gpw" ] \
        && tr '\0' ' ' < "/proc/$_gpw/cmdline" 2>/dev/null | grep -q "printx.sh pgwatch"; then
        exit 0
    fi
    echo $$ > "$RUN_DIR/pgwatch.pid" 2>/dev/null
    mkdir -p "$PG_LOGD" 2>/dev/null
    while [ -d "$MODULE_PATH" ]; do
        sleep 15
        _wg=$(cat "$RUN_DIR/crond_watch.pid" 2>/dev/null)
        _wok=0
        case "$_wg" in
            ''|*[!0-9]*) ;;
            *)
                if [ -e "/proc/$_wg" ] && tr '\0' ' ' < "/proc/$_wg/cmdline" 2>/dev/null | grep -q "printx.sh watch "; then
                    _wok=1
                fi
                ;;
        esac
        if [ "$_wok" -eq 0 ]; then
            pg_log "GUARD watch 失联，重新拉起"
            MODULE_PATH="$MODULE_PATH" RUN_DIR="$RUN_DIR" \
                setsid sh "$MODULE_PATH/printx.sh" watch >/dev/null 2>&1 &
            sleep 5
        fi
    done
    exit 0
fi

# =====================================================================
# pg —— 进程守护采样（常驻）
# pg_once —— 一次性诊断（只读排行，不动手）
# pg_unfreeze —— 批量解冻（卸载/关开关时调用）
# =====================================================================
if [ "$CMD" = "pg" ]; then
    pg_run_loop
    exit 0
fi

if [ "$CMD" = "pg_once" ]; then
    pg_once "$@"
    exit 0
fi

if [ "$CMD" = "pg_unfreeze" ]; then
    mkdir -p "$PG_STATE" 2>/dev/null
    pg_unfreeze_all
    echo "已解冻冻结表内进程"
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
# status / action —— 无界面模块的唯一入口
# 点面具的「操作」= action：立刻跑一轮清理，再把结果打出来。
# 命令行看状态用 status。两条都不弹界面、不唤起浏览器。
# =====================================================================
case "$CMD" in
status|action)

    show_status() {
        echo "=== 清理守护 ==="
        echo "当前配置：$([ "$PrintX_DryRun" = "true" ] && echo 演练模式 || echo 正式模式)  调度：$(sched_label)  回收站：$([ "$PrintX_Trash" = "true" ] && echo 开启 || echo 关闭)"
        if [ -f "$SUM_file" ]; then
            echo "--- 上次运行 ---"
            sed -n '1,12p' "$SUM_file"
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
        if ps -A -o args 2>/dev/null | grep "printx.sh watch" | grep -v grep | grep -q .; then
            echo "存活看护：运行中"
        else
            echo "存活看护：未运行"
        fi
        # 进程守护：总开关 + 采样进程 + 心跳年龄，三项一起才说明真的在干活
        if [ "$PG_ENABLE" -eq 1 ]; then
            _sp=$(cat "$PG_RUN/mon.pid" 2>/dev/null)
            _sok=0
            case "$_sp" in
                ''|*[!0-9]*) ;;
                *) [ -e "/proc/$_sp" ] && tr '\0' ' ' < "/proc/$_sp/cmdline" 2>/dev/null | grep -q "printx.sh pg " && _sok=1 ;;
            esac
            if [ "$_sok" -eq 1 ]; then
                _shb=$(cat "$PG_RUN/mon.hb" 2>/dev/null)
                case "$_shb" in ''|*[!0-9]*) _shb=0 ;; esac
                echo "进程守护：运行中（pid=$_sp，间隔 ${PG_INTERVAL}s，心跳 $(( $(date +%s) - _shb ))s 前，阈值 ${PG_CPU}%）"
            else
                echo "进程守护：未运行（开关开启，但采样进程不在）"
            fi
        else
            echo "进程守护：已关闭"
        fi
        memfree=$(awk '/^MemAvailable:/ {print int($2 / 1024); exit}' /proc/meminfo 2>/dev/null)
        echo "内存回收：$([ "$PrintX_MemClean" = "true" ] && echo 开启 || echo 关闭)  当前可用 ${memfree:-?}MB（阈值 ${PrintX_MemGateMB}MB）"
        echo "日志/取证：$([ "$PrintX_LogClean" = "true" ] && echo "开启（保留 ${PrintX_LogKeepDays} 天）" || echo 关闭)  系统垃圾：$([ "$PrintX_JunkClean" = "true" ] && echo "开启（保留 ${PrintX_JunkKeepDays} 天）" || echo 关闭)"
    }

    case "$CMD" in
        status) show_status; exit 0 ;;
        action)
            sh "$MODULE_PATH/printx.sh" clean >/dev/null 2>&1
            show_status
            exit 0
            ;;
    esac
    ;;
esac
# =====================================================================
# 清理主流程
# =====================================================================

# 未知子命令直接报错：不落到清理流程（打错一个字母就真清理是不可接受的）
if [ -z "$MODE" ]; then
    echo "未知命令：$CMD"
    echo "用法：sh printx.sh <clean|dry|trim|mem|report|check <路径>|trash|restore <批次>|purge <批次|all>|sdk|hollow|status|action>"
    exit 2
fi

# ---------- 清理互斥锁 ----------
# 定时触发时用户可能同时在管理器点「立即清理」。两个进程同时遍历、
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
cat > "$BLACK_file" <<EOF
# 循环清理黑名单（私有版）
# 只允许填写缓存/日志/临时目录。应用数据目录（databases、files、lib、
# app_assets、plugins）默认会被安全策略拒绝，需开启 PrintX_AllowAppData 才放行。
# 每行一个路径；行首 # 为注释；支持 * 通配。

# 抖音
/data/user/0/com.ss.android.ugc.aweme/cache
$MEDIA_ROOT/Android/data/com.ss.android.ugc.aweme/cache

# 微信
/data/data/com.tencent.mm/cache/
$MEDIA_ROOT/Android/data/com.tencent.mm/cache

# QQ
$MEDIA_ROOT/Android/data/com.tencent.mobileqq/cache

# 哔哩哔哩
/data/data/tv.danmaku.bili/cache

# 通用浏览器/临时目录
$MEDIA_ROOT/browser/
$MEDIA_ROOT/Catfish/
$MEDIA_ROOT/ttscache/

# 系统应用数据外的日志
$MEDIA_ROOT/*_*_log.txt
EOF
fi

# ---------- 默认白名单 ----------
if [ ! -f "$WHITE_file" ]; then
cat > "$WHITE_file" <<EOF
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
$MEDIA_ROOT/Android/PrintX
$MEDIA_ROOT/DCIM
$MEDIA_ROOT/Pictures
$MEDIA_ROOT/Download
$MEDIA_ROOT/Documents
$MEDIA_ROOT/Music
$MEDIA_ROOT/Movies
EOF
fi

# ---------- 硬保护（任何配置都不能删） ----------
hard_denied() {
    case "$1" in
        ""|"/"|"/data"|"/data/"|"/data/media"|"$MEDIA_ROOT"|"$MEDIA_ROOT/") return 0 ;;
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
        "$MEDIA_ROOT"/Android/data/*) echo "${1#"$MEDIA_ROOT"/Android/data/}" | cut -d/ -f1 ;;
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
        for p in "$TRASH"/*; do
            [ -d "$p" ] || continue
            d=${p##*/}
            age=$((now - d))
            [ "$age" -lt 0 ] && continue
            [ "$age" -ge "$expire" ] && say "演练-将真删过期批次 $d（未执行）"
        done
        return 0
    fi
    for p in "$TRASH"/*; do
        [ -d "$p" ] || continue
        d=${p##*/}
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
        for d in "${SYS_ROOT}/data/anr" "${SYS_ROOT}/data/tombstones" "${SYS_ROOT}/data/system/dropbox" "${SYS_ROOT}/data/log"; do
            junk_list_dir_files "$d" "$PrintX_LogKeepDays"
        done
    fi

    # 系统垃圾：缩略图整目录 / LOST.DIR / 跨平台垃圾文件 / /data/app 孤儿安装包
    if [ "$PrintX_JunkClean" = "true" ]; then
        # 缩略图缓存：清超过保留天数的缩略图文件，保留 .nomedia/.database_uuid 让目录结构完整
        for d in "$MEDIA_ROOT/DCIM/.thumbnails" "$MEDIA_ROOT/Pictures/.thumbnails"; do
            [ -d "$d" ] || continue
            find "$d" -type f -mtime +"$PrintX_JunkKeepDays" ! -name ".nomedia" ! -name ".database_uuid" 2>/dev/null > "$CONF_DIR/.junk.list"
            junk_apply_list
        done

        find "$MEDIA_ROOT" -maxdepth 5 \( -name ".DS_Store" -o -name "._*" -o -name "Thumbs.db" \) -type f -mtime +"$PrintX_JunkKeepDays" 2>/dev/null > "$CONF_DIR/.junk.list"
        junk_apply_list

        # LOST.DIR（文件系统丢失簇目录，整体可删）
        find "$MEDIA_ROOT" -maxdepth 2 -name "LOST.DIR" -type d 2>/dev/null > "$CONF_DIR/.junk.list"
        junk_apply_list

        # /data/app 根目录下不属于任何包目录的 apk 残留（系统安装后遗留）
        find "${SYS_ROOT}/data/app" -maxdepth 1 -type f -name "*.apk" 2>/dev/null > "$CONF_DIR/.junk.list"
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
        for d in "${SYS_ROOT}/data/ota_package" "${SYS_ROOT}/data/updates" "${SYS_ROOT}/data/system/ota"; do
            extra_empty_dir "$d"
        done
    fi

    # 2. 系统重建型缓存
    # 严禁清 /data/resource-cache：其中是 idmap（系统资源覆盖映射），
    # 只在开机时由系统生成，运行时删除会让 zygote fork 新进程时 SIGABRT，
    # 导致所有新应用都无法启动（v1.3.25 真实事故）。已永久移出目标列表，
    # 并在 extra_forbidden() 中兜底拦截。
    if [ "$PrintX_SysCacheClean" = "true" ]; then
        for d in "${SYS_ROOT}/data/system/package_cache" "${SYS_ROOT}/data/system/heapdump"; do
            extra_empty_dir "$d"
        done
    fi

    # 3. WebView / Chromium 缓存：只清 Cache 类目录内的内容
    #    Cookies / Local Storage / IndexedDB 一律不动，避免掉登录态
    if [ "$PrintX_WebViewClean" = "true" ]; then
        find "${SYS_ROOT}/data/data" "${SYS_ROOT}/data/user_de/0" -maxdepth 8 -type d -path "*/app_webview/*" \
            \( -name Cache -o -name "Code Cache" -o -name GPUCache -o -name "HTTP Cache" -o -name CacheStorage \) 2>/dev/null > "$CONF_DIR/.extra.list"
        while IFS= read -r d; do
            [ -d "$d" ] || continue
            extra_empty_dir "$d"
        done < "$CONF_DIR/.extra.list"
        rm -f "$CONF_DIR/.extra.list"
    fi

    # 4. 通用外部缓存（默认关闭，按过期天数）
    if [ "$PrintX_AppDataCacheClean" = "true" ]; then
        find "$MEDIA_ROOT/Android/data" -maxdepth 3 -type d -name cache 2>/dev/null > "$CONF_DIR/.extra.list"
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

# ---------- 第三方 SDK 残留 ----------
# 两类目标，都在 0 盘（MEDIA_ROOT，默认 /data/media/0，即内部存储根）：
#  1) 已知 SDK 名单目录：游戏/广告/支付 SDK 把 ng_ac_dat、sqlite、统计日志直接丢在用户根目录，
#     app 卸载后这些目录不会自己消失
#  2) 哈希嵌套目录：<hex32>/<hex32>/x.so 这种三轮 md5 目录里只塞一个几百字节文件，
#     实测内容是 OAID 设备标识 JSON，扩展名故意写成 .so，.jpg/.png 同样是 250 字节假图
# 判据一律保守：目录超 5MB、含单个 >1MB 文件、命中白名单，一律不删。
SDK_MSG="未执行"
SDK_N=0
SDK_KB=0
SDK_SKIP=0

is_hex32() {
    printf '%s' "$1" | grep -qE '^[0-9a-f]{32}$'
}

# 名单目录可整删的前提：没有大文件、总体积不超标（防止同名用户目录被误伤）
sdk_root_ok() {
    _big=$(find "$1" -type f -size +1024k 2>/dev/null | head -1)
    [ -n "$_big" ] && return 1
    _skb=$(du -sk "$1" 2>/dev/null | awk '{print $1}')
    [ -z "$_skb" ] && _skb=0
    [ "$_skb" -le 5120 ] || return 1
    return 0
}

sdk_residue_scan() {
    [ "$PrintX_SdkResidue" = "true" ] || { SDK_MSG="关闭"; return 0; }
    [ "$GATE" = "执行" ] || { SDK_MSG="跳过（未达清理条件）"; return 0; }
    _sroot="$MEDIA_ROOT"
    _slist="$CONF_DIR/.sdk.list"
    : > "$_slist"

    # 1) 已知 SDK 名单目录（根层）
    for _sn in $(printf '%s' "$PrintX_SdkNames" | tr ',' ' '); do
        _sp="$_sroot/$_sn"
        [ -d "$_sp" ] || continue
        if ! sdk_root_ok "$_sp"; then
            say "已跳过(SDK目录超限或含大文件): $_sp"
            SDK_SKIP=$((SDK_SKIP + 1))
            continue
        fi
        echo "$_sp" >> "$_slist"
    done

    # 2) 哈希嵌套目录：两层 32 位 hex 且整棵子树 ≤64KB
    if [ "$PrintX_HashDir" = "true" ]; then
        find "$_sroot" -mindepth 3 -maxdepth 4 -type d \
            ! -path "$_sroot/Android*" ! -path "$_sroot/DCIM*" ! -path "$_sroot/Pictures*" \
            ! -path "$_sroot/Documents*" ! -path "$_sroot/Download*" ! -path "$_sroot/Movies*" \
            ! -path "$_sroot/Music*" 2>/dev/null > "$CONF_DIR/.hashdir.list"
        while IFS= read -r _sh; do
            is_hex32 "${_sh##*/}" || continue
            is_hex32 "$(basename "$(dirname "$_sh")")" || continue
            _hkb=$(du -sk "$_sh" 2>/dev/null | awk '{print $1}')
            [ -z "$_hkb" ] && _hkb=0
            if [ "$_hkb" -gt 64 ]; then
                SDK_SKIP=$((SDK_SKIP + 1))
                continue
            fi
            echo "$_sh" >> "$_slist"
        done < "$CONF_DIR/.hashdir.list"
        rm -f "$CONF_DIR/.hashdir.list"
    fi

    # 3) 伪装扩展名：小体积 .so 但不是 ELF 头，直接按单文件处理
    if [ "$PrintX_FakeExt" = "true" ]; then
        find "$_sroot" -maxdepth 4 -type f -name '*.so' -size -8k 2>/dev/null > "$CONF_DIR/.fakeext.list"
        while IFS= read -r _sf; do
            _magic=$(head -c 4 "$_sf" 2>/dev/null | od -An -tx1 | tr -d ' \n')
            [ "$_magic" = "7f454c46" ] && continue
            echo "$_sf" >> "$_slist"
        done < "$CONF_DIR/.fakeext.list"
        rm -f "$CONF_DIR/.fakeext.list"
    fi

    if [ -s "$_slist" ]; then
        sort -u "$_slist" > "$_slist.u" 2>/dev/null && mv -f "$_slist.u" "$_slist"
        while IFS= read -r _sp; do
            [ -e "$_sp" ] || continue
            _kb=$(du -sk "$_sp" 2>/dev/null | awk '{print $1}')
            [ -z "$_kb" ] && _kb=0
            if [ "$PrintX_DryRun" = "true" ]; then
                say "演练-将删除(SDK残留) $_sp (${_kb}KB)"
                SDK_N=$((SDK_N + 1)); SDK_KB=$((SDK_KB + _kb))
                continue
            fi
            delete_path "$_sp"
            [ -e "$_sp" ] || { SDK_N=$((SDK_N + 1)); SDK_KB=$((SDK_KB + _kb)); }
        done < "$_slist"
    fi
    rm -f "$_slist"

    if [ "$PrintX_DryRun" = "true" ]; then
        SDK_MSG="演练：命中 ${SDK_N} 项（${SDK_KB}KB）"
    else
        SDK_MSG="清理 ${SDK_N} 项，释放 ${SDK_KB}KB"
    fi
    [ "$SDK_SKIP" -gt 0 ] && SDK_MSG="$SDK_MSG，跳过 ${SDK_SKIP} 项"
}

# ---------- 残留报告 ----------
# 两个正常手机几乎一定存在、但用户自己看不见的残留源：
#  1) 用户根目录下以包名命名的目录（com.* / cn.* / org.*），多为 SDK 或旧版应用直写
#  2) 应用卸载后留下的 Android/data、Android/obb 目录——包名已不在 pm 列表里
# 默认只报告不删：这些目录可能存着用户数据，删了不可逆。
RPT_MSG="未执行"
RPT_N=0
RPT_FILE="$CONF_DIR/残留报告.txt"

residue_report() {
    [ "$PrintX_ReportResidue" = "true" ] || { RPT_MSG="关闭"; return 0; }
    [ "$GATE" = "执行" ] || { RPT_MSG="跳过（空间充足）"; return 0; }
    _rroot="$MEDIA_ROOT"
    _inst="$CONF_DIR/.installed.txt"
    pm list packages 2>/dev/null | sed 's/^package://' | sort > "$_inst" 2>/dev/null
    : > "$RPT_FILE.tmp"

    # 1) 根层裸包名目录
    for _rd in "$_rroot"/com.* "$_rroot"/cn.* "$_rroot"/org.*; do
        [ -d "$_rd" ] || continue
        _rkb=$(du -sk "$_rd" 2>/dev/null | awk '{print $1}')
        [ -z "$_rkb" ] && _rkb=0
        printf '根目录包名目录\t%s\t%sKB\n' "$_rd" "$_rkb" >> "$RPT_FILE.tmp"
        RPT_N=$((RPT_N + 1))
    done

    # 2) 卸载残留：Android/data 与 Android/obb
    for _rsub in data obb; do
        [ -d "$_rroot/Android/$_rsub" ] || continue
        for _rp in "$_rroot/Android/$_rsub"/*; do
            [ -d "$_rp" ] || continue
            _rpkg=${_rp##*/}
            grep -qx "$_rpkg" "$_inst" 2>/dev/null && continue
            _rkb=$(du -sk "$_rp" 2>/dev/null | awk '{print $1}')
            [ -z "$_rkb" ] && _rkb=0
            printf '卸载残留 Android/%s\t%s\t%sKB\n' "$_rsub" "$_rp" "$_rkb" >> "$RPT_FILE.tmp"
            RPT_N=$((RPT_N + 1))
            _okeep=0
            for _ok in $(printf '%s' "$PrintX_OrphanKeep" | tr ',' ' '); do
                [ "$_rpkg" = "$_ok" ] && { _okeep=1; break; }
            done
            if [ "$_okeep" = "1" ]; then
                say "已跳过(孤儿排除名单) $_rp"
                continue
            fi
            # 不能复用 delete_path：它按「应用数据且非缓存」保护 Android/data 下的目录，
            # 会把孤儿目录一起挡掉。这里已经用 pm 列表证明包名不存在，单独走回收站通道。
            if hard_denied "$_rp" || whitelisted "$_rp"; then
                say "已跳过(保护/白名单) $_rp"
            elif trash_put "$_rp"; then
                say "孤儿数据目录已移入回收站 $_rp"
            else
                say "已跳过(回收站写入失败) $_rp"
            fi
        done
    done

    rm -f "$_inst"
    if [ "$RPT_N" -gt 0 ]; then
        {
            echo "# 生成时间：$(date +"%Y-%m-%d %H:%M:%S")"
            echo "# 孤儿目录（包名已不在应用列表）已进回收站；要保留某项请写进 PrintX_OrphanKeep"
            cat "$RPT_FILE.tmp"
        } > "$RPT_FILE" 2>/dev/null
        RPT_MSG="发现 ${RPT_N} 项（见 残留报告.txt）"
        say "残留报告：${RPT_N} 项，已写入 ${RPT_FILE}"
    else
        : > "$RPT_FILE" 2>/dev/null
        RPT_MSG="未发现残留"
    fi
    rm -f "$RPT_FILE.tmp"
}

# ---------- 空壳目录链 ----------
# 判据不看目录名，只看内容，两级收敛：
#  1) 整棵子树 0 个文件 → 纯空壳（SDK 初始化时建了骨架却没写入）→ 整棵进回收站
#  2) 子树里有文件 → 逐个文件判是不是残留特征文件；全是才收整棵，有一个不是就整棵留下
HOLLOW_MSG="未执行"
HOLLOW_N=0
HOLLOW_KB=0
HOLLOW_KEEP=0

# 返回 0 = 这个是残留特征文件（0 字节空壳 / 伪装扩展名 / 设备标识小缓存）
is_residue_file() {
    _rf="$1"
    [ -f "$_rf" ] || return 1
    _rsz=$(wc -c < "$_rf" 2>/dev/null | tr -d ' \n')
    [ -z "$_rsz" ] && _rsz=0
    [ "$_rsz" -eq 0 ] && return 0
    # 大文件一律不碰：真库、真图、真视频都可能超过这个尺寸
    [ "$_rsz" -gt 8192 ] && return 1
    _rm=$(head -c 4 "$_rf" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    case "$_rf" in
        *.so)
            [ "$_rm" = "7f454c46" ] && return 1
            return 0
            ;;
        *.jpg|*.jpeg)
            case "$_rm" in ffd8ff*) return 1 ;; *) return 0 ;; esac
            ;;
        *.png)
            [ "$_rm" = "89504e47" ] && return 1
            return 0
            ;;
        *.gif)
            case "$_rm" in 47494638*) return 1 ;; *) return 0 ;; esac
            ;;
        *.webp)
            case "$_rm" in 52494646*) return 1 ;; *) return 0 ;; esac
            ;;
    esac
    # 其余小文件：内容开头是 OAID 类设备标识缓存（{"t":"...","s":"...","data":{"dt":"OAID"...}}）
    head -c 64 "$_rf" 2>/dev/null | grep -q '^{"t":"' && return 0
    return 1
}

hollow_scan() {
    [ "$PrintX_RootHollow" = "true" ] || { HOLLOW_MSG="关闭"; return 0; }
    [ "$GATE" = "执行" ] || { HOLLOW_MSG="跳过（空间充足）"; return 0; }
    _hroot="$MEDIA_ROOT"
    _hmax=${PrintX_HollowMaxKB:-64}
    for _hd in "$_hroot"/*; do
        [ -d "$_hd" ] || continue
        [ -L "$_hd" ] && continue
        _hb=${_hd##*/}
        case "$_hb" in
            Android|DCIM|Pictures|Movies|Music|Download|Downloads|Documents|"My Documents"|TpTestReport|LOST.DIR|Notifications|Ringtones|Alarms|Podcasts|Audiobooks|Recordings)
                continue ;;
        esac
        _hprot=0
        for _hk in $(printf '%s' "$PrintX_HollowKeep" | tr ',' ' '); do
            [ "$_hb" = "$_hk" ] && { _hprot=1; break; }
        done
        [ "$_hprot" = "1" ] && continue
        hard_denied "$_hd" && continue
        whitelisted "$_hd" && continue

        _hkb=$(du -sk "$_hd" 2>/dev/null | awk '{print $1}')
        [ -z "$_hkb" ] && _hkb=0
        # 超过 512MB 的目录不做全量遍历，直接放行
        if [ "$_hkb" -gt 524288 ]; then
            HOLLOW_KEEP=$((HOLLOW_KEEP + 1))
            continue
        fi
        _hfiles=$(find "$_hd" -type f 2>/dev/null | wc -l | tr -d ' ')
        [ -z "$_hfiles" ] && _hfiles=0

        _hit=0
        if [ "$_hfiles" -eq 0 ]; then
            [ "$_hkb" -le "$_hmax" ] && _hit=1
            _why="空壳 0 文件"
        else
            _htot=0; _hbad=0
            while IFS= read -r _hf; do
                [ -n "$_hf" ] || continue
                _htot=$((_htot + 1))
                is_residue_file "$_hf" && _hbad=$((_hbad + 1))
            done <<HOLLOWEOF
$(find "$_hd" -type f 2>/dev/null)
HOLLOWEOF
            if [ "$_htot" -gt 0 ] && [ "$_hbad" -eq "$_htot" ]; then
                _hit=1
                _why="文件 ${_htot} 个全为残留"
            else
                _why="含非残留文件（${_htot} 个中残留 ${_hbad} 个）"
            fi
        fi

        if [ "$_hit" != "1" ]; then
            HOLLOW_KEEP=$((HOLLOW_KEEP + 1))
            say "已跳过(空壳目录: $_why) $_hd"
            continue
        fi
        if [ "$PrintX_DryRun" = "true" ]; then
            say "演练-将删除空壳目录 $_hd ($_why / ${_hkb}KB)"
            HOLLOW_N=$((HOLLOW_N + 1)); HOLLOW_KB=$((HOLLOW_KB + _hkb))
            continue
        fi
        if trash_put "$_hd"; then
            HOLLOW_N=$((HOLLOW_N + 1)); HOLLOW_KB=$((HOLLOW_KB + _hkb))
            say "空壳目录已移入回收站 $_hd ($_why / ${_hkb}KB)"
        else
            HOLLOW_KEEP=$((HOLLOW_KEEP + 1))
            say "已跳过(回收站写入失败) $_hd"
        fi
    done

    if [ "$PrintX_DryRun" = "true" ]; then
        HOLLOW_MSG="演练：命中 ${HOLLOW_N} 项（${HOLLOW_KB}KB）"
    else
        HOLLOW_MSG="清理 ${HOLLOW_N} 项，释放 ${HOLLOW_KB}KB"
    fi
    [ "$HOLLOW_KEEP" -gt 0 ] && HOLLOW_MSG="$HOLLOW_MSG，保留 ${HOLLOW_KEEP} 项"
}

# ---------- 根目录调试残留 ----------
# 只扫 MEDIA_ROOT（0 盘）第一层，不递归。三类都是 PC 端 adb 调试留在根目录的产物，
# 正常使用不会出现在这里：
#  1) 截屏 PNG  —— screencap 输出，宽高恰好等于屏幕物理分辨率。这是行为特征，比文件名可靠
#  2) 界面 dump XML —— uiautomator dump 输出，首行固定是 <hierarchy rotation=
#  3) NSS 证书库 DB —— SQLite 头 + nssPublic/nssPrivate 表名；Firefox 的库本该待在 /data/data 下
# 判据全落在文件内容上而不是文件名：改过名的照样抓得到，同名的用户文件也不会被误伤。
# 默认只清 PrintX_DbgAge 天前的——刚抓下来还在调试的不动，且全部走回收站可还原。
DBG_MSG="未执行"
DBG_N=0
DBG_KB=0
DBG_SKIP=0

# 屏幕物理分辨率，形如 1264x2780；取不到就返回空，PNG 判定随之整体放弃（宁可不删）
screen_wh() {
    _swh=$(wm size 2>/dev/null | awk '/Physical size:/ {print $NF; exit}')
    [ -n "$_swh" ] || _swh=$(wm size 2>/dev/null | awk '/Override size:/ {print $NF; exit}')
    printf '%s' "$_swh"
}

# 是 PNG 且宽高正好等于屏幕分辨率
is_screencap_png() {
    [ "$(head -c 8 "$1" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "89504e470d0a1a0a" ] || return 1
    [ -n "$_SWH" ] || return 1
    set -- $(od -An -tu1 -j16 -N8 "$1" 2>/dev/null)
    [ $# -eq 8 ] || return 1
    [ "$(( $1 * 16777216 + $2 * 65536 + $3 * 256 + $4 ))x$(( $5 * 16777216 + $6 * 65536 + $7 * 256 + $8 ))" = "$_SWH" ]
}

# 是 uiautomator dump 出来的界面层级
is_uidump_xml() {
    head -c 96 "$1" 2>/dev/null | grep -q '<hierarchy rotation='
}

# 是 NSS（Firefox/Gecko）证书库或其副本
# 表名用 grep -a 直接扫二进制：toybox 的 tr 不支持 [:print:] 这种 POSIX 字符类，
# 走 tr -c '[:print:]' '\n' 会把可打印字符一并替换掉，表名永远匹配不到。
is_nss_db() {
    [ "$(head -c 15 "$1" 2>/dev/null)" = "SQLite format 3" ] || return 1
    grep -aqE 'nssPublic|nssPrivate' "$1" 2>/dev/null
}

dbg_residue_scan() {
    [ "$PrintX_DbgResidue" = "true" ] || { DBG_MSG="关闭"; return 0; }
    # 演练也要走一遍：否则 dry 看不到命中清单，用户没法预判下次定时会清掉什么。
    if [ "$GATE" != "执行" ] && [ "$PrintX_DryRun" != "true" ]; then DBG_MSG="跳过（未达清理条件）"; return 0; fi
    _droot="$MEDIA_ROOT"
    _dage=${PrintX_DbgAge:-1}
    case "$_dage" in ''|*[!0-9]*) _dage=1 ;; esac
    _SWH=$(screen_wh)
    : > "$CONF_DIR/.dbg.list"

    find "$_droot" -mindepth 1 -maxdepth 1 -type f 2>/dev/null > "$CONF_DIR/.dbg.all"
    while IFS= read -r _df; do
        [ -n "$_df" ] || continue
        [ -f "$_df" ] || continue
        [ -L "$_df" ] && continue
        _dbn=${_df##*/}
        _dprot=0
        for _dk in $(printf '%s' "$PrintX_DbgKeep" | tr ',' ' '); do
            [ "$_dbn" = "$_dk" ] && { _dprot=1; break; }
        done
        [ "$_dprot" = "1" ] && { DBG_SKIP=$((DBG_SKIP + 1)); continue; }
        # 太新的不动：正在调试时刚抓下来的截图/XML 不该立刻被清
        if [ "$_dage" -gt 0 ] && [ -n "$(find "$_df" -mtime -"$_dage" 2>/dev/null)" ]; then
            DBG_SKIP=$((DBG_SKIP + 1))
            continue
        fi
        _dsz=$(wc -c < "$_df" 2>/dev/null | tr -d ' \n')
        [ -z "$_dsz" ] && _dsz=0
        [ "$_dsz" -gt 8388608 ] && continue
        _dkind=""
        is_uidump_xml "$_df" && _dkind="界面dump"
        [ -z "$_dkind" ] && is_screencap_png "$_df" && _dkind="截屏"
        [ -z "$_dkind" ] && is_nss_db "$_df" && _dkind="证书库"
        [ -n "$_dkind" ] || continue
        printf '%s\t%s\n' "$_dkind" "$_df" >> "$CONF_DIR/.dbg.list"
    done < "$CONF_DIR/.dbg.all"
    rm -f "$CONF_DIR/.dbg.all"

    if [ -s "$CONF_DIR/.dbg.list" ]; then
        while IFS= read -r _dline; do
            [ -n "$_dline" ] || continue
            # 用 tab 分隔 + cut 切分：Android mksh 下 ${var#*|} 的 | 会被当作模式分隔符，
            # 展开结果仍是整串，路径永远取不出来（表现为命中 0 项）。
            _dkind=$(printf '%s' "$_dline" | cut -f1)
            _dp=$(printf '%s' "$_dline" | cut -f2-)
            [ -e "$_dp" ] || continue
            _dkb=$(du -sk "$_dp" 2>/dev/null | awk '{print $1}')
            [ -z "$_dkb" ] && _dkb=0
            if [ "$PrintX_DryRun" = "true" ]; then
                say "演练-将删除(调试残留:$_dkind) $_dp (${_dkb}KB)"
                DBG_N=$((DBG_N + 1)); DBG_KB=$((DBG_KB + _dkb))
                continue
            fi
            if trash_put "$_dp"; then
                DBG_N=$((DBG_N + 1)); DBG_KB=$((DBG_KB + _dkb))
                say "调试残留已移入回收站($_dkind) $_dp"
            else
                DBG_SKIP=$((DBG_SKIP + 1))
                say "已跳过(回收站写入失败) $_dp"
            fi
        done < "$CONF_DIR/.dbg.list"
    fi
    rm -f "$CONF_DIR/.dbg.list"

    if [ "$PrintX_DryRun" = "true" ]; then
        DBG_MSG="演练：命中 ${DBG_N} 项（${DBG_KB}KB）"
    else
        DBG_MSG="清理 ${DBG_N} 项，释放 ${DBG_KB}KB"
    fi
    [ "$DBG_SKIP" -gt 0 ] && DBG_MSG="$DBG_MSG，保留 ${DBG_SKIP} 项"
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
    for p in "$TRASH"/*; do
        [ -d "$p" ] || continue
        d=${p##*/}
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

# 配置里改了调度档位不必等重启：每轮先对账 cron，不一致就重写，crond 会自动重读
apply_cron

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

# 手动触发：只跑 SDK 残留扫描，不带动整轮清理（排障时单独跑）
if [ "$MODE" = "sdk" ]; then
    GATE="执行"
    sdk_residue_scan
    echo "$SDK_MSG"
    exit 0
fi

# 手动触发：只跑空壳目录扫描（排障时单独跑）
if [ "$MODE" = "hollow" ]; then
    GATE="执行"
    hollow_scan
    echo "$HOLLOW_MSG"
    exit 0
fi

# 手动触发：只跑根目录调试残留扫描（排障时单独跑）
if [ "$MODE" = "dbg" ]; then
    GATE="执行"
    dbg_residue_scan
    echo "$DBG_MSG"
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

if [ "$GATE" = "执行" ] && [ "$PrintX_SdkResidue" = "true" ]; then
    sdk_residue_scan
fi

if [ "$GATE" = "执行" ] && [ "$PrintX_RootHollow" = "true" ]; then
    hollow_scan
fi

# 演练也跑：dry 要能列出「下次定时会清掉哪些调试残留」，否则这项等于不可预演
if [ "$PrintX_DbgResidue" = "true" ] && { [ "$GATE" = "执行" ] || [ "$PrintX_DryRun" = "true" ]; }; then
    dbg_residue_scan
fi

if [ "$GATE" = "执行" ] && [ "$PrintX_ReportResidue" = "true" ]; then
    residue_report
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
        echo "SDK 残留清理：$SDK_MSG"
        echo "空壳目录：$HOLLOW_MSG"
        echo "调试残留清理：$DBG_MSG"
        echo "残留报告：$RPT_MSG"
        echo "移入回收站：$TRASHED 项 / ${TRASHKB}KB"
        echo "回收站真删：$PURGED 项 / ${PURGEKB}KB"
        echo "直接删除：${DIR} 文件夹 / ${FILE} 文件"
        echo "被跳过条目：$SKIPPED"
        echo "当前可用：$((avail / 1024))MB（已用 $(df_used_pct)%）"
    } > "$SUM_file.tmp" 2>/dev/null && mv -f "$SUM_file.tmp" "$SUM_file" 2>/dev/null
fi

exit 0
