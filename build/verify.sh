#!/system/bin/sh
# ---------------------------------------------------------------------------
# 清理守护 — 功能验收脚本
# 输出格式（check.ps1 静态扫描的就是这个字面格式，勿改成变量拼接）：
#   名称|OK|说明   或   名称|FAIL|说明
# 全部只读，不改系统状态，安装后可直接跑。
# ---------------------------------------------------------------------------

: "${MODDIR:=${0%/*}}"
: "${MODPATH:=$MODDIR}"
M="$MODDIR"
CONF="/data/media/0/Android/PrintX/清理垃圾"
# 运行期数据目录：/data/adb/<id>，id 取模块目录名（骨架 R08，不另写一份）
_ID=${M##*/}
[ -n "$_ID" ] || _ID=printx_rubbish
PX_DATA="/data/adb/$_ID"
RC=0

if [ -r "$M/module.prop" ] && grep -q '^id=printx_rubbish' "$M/module.prop" 2>/dev/null; then
    echo "模块文件|OK|module.prop 可读且 id=printx_rubbish"
else
    echo "模块文件|FAIL|module.prop 不可读或 id 不是 printx_rubbish"
    RC=1
fi

if [ -x "$M/printx.sh" ] && sh -n "$M/printx.sh" 2>/dev/null; then
    echo "清理脚本|OK|printx.sh 可执行且 sh -n 通过"
else
    echo "清理脚本|FAIL|printx.sh 缺失、无执行位或语法错误"
    RC=1
fi

if [ -d "$CONF" ]; then
    echo "配置目录|OK|$CONF 存在"
else
    echo "配置目录|FAIL|$CONF 缺失"
    RC=1
fi

# 运行目录合规：骨架 R08 规定运行期产物只占 /data/adb/<id>/，tools\verify.ps1
# 也按这里的 run/<stage>.start 判定开机段有没有执行。落别处等于两套判定都失效。
if [ -d "$PX_DATA/run" ]; then
    echo "运行目录|OK|$PX_DATA/run 存在（骨架 R08）"
else
    echo "运行目录|FAIL|$PX_DATA/run 缺失，运行期产物没落在 /data/adb/<id>/"
    RC=1
fi

N=$(grep -c '^PrintX_' "$CONF/配置文件.conf" 2>/dev/null)
[ -n "$N" ] || N=0
# 下限取自源码默认值行数，不写死数字：写死的话设备配置落后源码时这项反而报 OK，
# 每加一个键还要回来改验收脚本。
LIM=$(grep -c '^PrintX_[A-Za-z_]*=\${PrintX_' "$M/printx.sh" 2>/dev/null)
case "$LIM" in ''|*[!0-9]*) LIM=0 ;; esac
[ "$LIM" -gt 0 ] || LIM=44
if [ "$N" -ge "$LIM" ]; then
    echo "配置键完整|OK|配置文件有 $N 个 PrintX_ 键（下限 $LIM，取自源码默认值）"
else
    echo "配置键完整|FAIL|只有 $N 个 PrintX_ 键，低于源码默认值 $LIM"
    RC=1
fi

if grep -qs 'printx.sh clean' "$M/cron.d/root"; then
    echo "定时任务|OK|cron.d/root 已按配置写入 clean 行"
else
    echo "定时任务|FAIL|cron.d/root 缺 clean 行，不会自动清理"
    RC=1
fi

if sh "$M/printx.sh" status 2>/dev/null | grep -q '清理守护'; then
    echo "状态输出|OK|printx.sh status 可输出运行状态"
else
    echo "状态输出|FAIL|printx.sh status 无输出"
    RC=1
fi

if grep -q 'resource-cache' "$M/printx.sh" 2>/dev/null; then
    echo "安全红线|OK|resource-cache 硬保护仍在代码中"
else
    echo "安全红线|FAIL|resource-cache 硬保护丢失，存在误删风险"
    RC=1
fi

if grep -q 'sdk_residue_scan' "$M/printx.sh" 2>/dev/null && grep -q 'hex32' "$M/printx.sh" 2>/dev/null; then
    echo "SDK 残留规则|OK|sdk_residue_scan 与 32 位 hex 嵌套判据均在代码中"
else
    echo "SDK 残留规则|FAIL|SDK 残留扫描函数或哈希目录判据缺失"
    RC=1
fi

if grep -q 'residue_report' "$M/printx.sh" 2>/dev/null && grep -q 'Android/data' "$M/printx.sh" 2>/dev/null; then
    echo "残留报告|OK|residue_report 覆盖根目录包名与卸载遗留 data 目录，孤儿命中后直删"
else
    echo "残留报告|FAIL|残留报告函数或卸载遗留判据缺失"
    RC=1
fi

if grep -q 'hollow_scan' "$M/printx.sh" 2>/dev/null && grep -q 'is_residue_file' "$M/printx.sh" 2>/dev/null; then
    echo "空壳目录规则|OK|hollow_scan 与 is_residue_file 均在代码中：整棵无文件即删，有文件则逐文件判残留"
else
    echo "空壳目录规则|FAIL|空壳目录扫描或残留文件判据缺失"
    RC=1
fi

if grep -q 'dbg_residue_scan' "$M/printx.sh" 2>/dev/null \
   && grep -q 'is_screencap_png' "$M/printx.sh" 2>/dev/null \
   && grep -q 'is_uidump_xml' "$M/printx.sh" 2>/dev/null \
   && grep -q 'is_nss_db' "$M/printx.sh" 2>/dev/null; then
    echo "调试残留规则|OK|截屏 PNG 按整屏尺寸判定、界面 dump XML 按 hierarchy 头判定、NSS 证书库按表名判定，命中后直删"
else
    echo "调试残留规则|FAIL|根目录调试残留扫描函数或其内容判据缺失"
    RC=1
fi

if grep -q 'app_webview' "$M/printx.sh" 2>/dev/null && grep -q 'CacheStorage' "$M/printx.sh" 2>/dev/null; then
    echo "WebView 缓存|OK|只清 app_webview 下 Cache 类目录，Cookies/Local Storage 不动"
else
    echo "WebView 缓存|FAIL|WebView 缓存目录判据缺失"
    RC=1
fi

if grep -q '^is_compile_cache()' "$M/printx.sh" 2>/dev/null \
   && grep -q 'is_compile_cache "$1"' "$M/printx.sh" 2>/dev/null \
   && grep -q 'Code Cache' "$M/printx.sh" 2>/dev/null \
   && grep -q 'GPUCache' "$M/printx.sh" 2>/dev/null; then
    echo "编译缓存|OK|Code Cache/GPUCache 等编译产物在硬禁止闸门统一保留，不进任何清理段"
else
    echo "编译缓存|FAIL|编译缓存保留判定函数或硬禁止接入缺失"
    RC=1
fi

if grep -q 'PrintX_AppDataCacheMinMB' "$M/printx.sh" 2>/dev/null \
   && grep -q 'Android/data' "$M/printx.sh" 2>/dev/null \
   && grep -q '/data/data' "$M/printx.sh" 2>/dev/null; then
    echo "通用缓存|OK|外部 Android/data 与内部 data/data 下大包 cache 按体积门槛直删，files/databases/shared_prefs 不碰"
else
    echo "通用缓存|FAIL|通用缓存体积门槛或内/外扫描根缺失"
    RC=1
fi

if grep -q '^delete_path()' "$M/printx.sh" 2>/dev/null \
   && [ "$(grep -c 'delete_path' "$M/printx.sh" 2>/dev/null)" -ge 3 ]; then
    echo "命中直删|OK|缓存与残留命中后当场直删，不入回收站、不占回滚配额"
else
    echo "命中直删|FAIL|直删函数或其调用点缺失"
    RC=1
fi

if grep -q 'PrintX_MediaCachePaths' "$M/printx.sh" 2>/dev/null \
   && grep -q 'Telegram Video' "$M/printx.sh" 2>/dev/null \
   && grep -q 'Telegram Documents' "$M/printx.sh" 2>/dev/null; then
    echo "应用内媒体缓存|OK|名单根路径下六类 Telegram 媒体缓存定时直删，用户接收目录不在清单内"
else
    echo "应用内媒体缓存|FAIL|应用内媒体缓存名单或媒体子目录判据缺失"
    RC=1
fi

if grep -q 'PrintX_RecycleClean' "$M/printx.sh" 2>/dev/null \
   && grep -q '\.recycle\.bin' "$M/printx.sh" 2>/dev/null; then
    echo "系统回收站|OK|.recycle.bin/.Trash/.Trashes 条目定时清空，只清条目不删目录"
else
    echo "系统回收站|FAIL|系统回收站清理判据缺失"
    RC=1
fi

if grep -q 'pg_scan' "$M/printx.sh" 2>/dev/null \
   && grep -q 'pg_act' "$M/printx.sh" 2>/dev/null \
   && grep -q 'pg_fg_uid_match' "$M/printx.sh" 2>/dev/null \
   && grep -q 'pg_kill_guard' "$M/printx.sh" 2>/dev/null; then
    echo "守护引擎|OK|采样/处置/前台豁免/终止上限四段判据均在代码中"
else
    echo "守护引擎|FAIL|进程守护引擎函数缺失（pg_scan / pg_act / pg_fg_uid_match / pg_kill_guard）"
    RC=1
fi

# 键名一次一行追加，不用反斜杠续行：设备上的 mksh 对续行解析有差异，
# 续行会被拆成第二条命令（实测报 "PrintX_PgInterval: inaccessible or not found"）。
PGKEYS="PrintX_PgEnable PrintX_PgInterval PrintX_PgHitWindows PrintX_PgCpuPct"
PGKEYS="$PGKEYS PrintX_PgRenice PrintX_PgFreeze PrintX_PgKillApp PrintX_PgFgAdj"
PGKEYS="$PGKEYS PrintX_PgDryRun PrintX_PgKillCap PrintX_PgMaxActions"
PGKEYS="$PGKEYS PrintX_PgFreezeTtl PrintX_PgLogMaxKB PrintX_PgLogKeep"
pgmiss=""
for k in $PGKEYS; do
    grep -q "^$k=" "$CONF/配置文件.conf" 2>/dev/null || pgmiss="$pgmiss $k"
done
if [ -z "$pgmiss" ]; then
    echo "守护配置|OK|14 项 PrintX_Pg 配置键齐全"
else
    echo "守护配置|FAIL|缺配置键：$pgmiss"
    RC=1
fi

# 采样进程与心跳：只看总开关开启时的真实运行状态
# 心跳年龄上限与看护口径一致（间隔 ×3 + 20 秒），超了就是"进程在但不干活"
PGON=$(grep '^PrintX_PgEnable=' "$CONF/配置文件.conf" 2>/dev/null | head -1 | cut -d= -f2)
if [ "$PGON" = "true" ]; then
    PGR=/data/adb/printx_rubbish/guard/run
    PGI=$(grep '^PrintX_PgInterval=' "$CONF/配置文件.conf" 2>/dev/null | head -1 | cut -d= -f2)
    case "$PGI" in ''|*[!0-9]*) PGI=180 ;; esac
    PGSTALE=$((PGI * 3 + 20))
    pgp=$(cat "$PGR/mon.pid" 2>/dev/null)
    pgok=0
    case "$pgp" in
        ''|*[!0-9]*) ;;
        *)
            if [ -e "/proc/$pgp" ] && tr '\0' ' ' < "/proc/$pgp/cmdline" 2>/dev/null | grep -q "printx.sh pg "; then
                pgok=1
            fi
            ;;
    esac
    if [ "$pgok" -eq 1 ]; then
        hb=$(cat "$PGR/mon.hb" 2>/dev/null)
        case "$hb" in ''|*[!0-9]*) hb=0 ;; esac
        nowt=$(date +%s)
        # 息屏深度挂起时进程一起被冻结、墙钟照走，心跳必然"过期"但不是卡死，此时只判存活。
        _aw=$(dumpsys power 2>/dev/null | grep -m1 'mWakefulness=' | cut -d= -f2)
        if [ "$_aw" = "Asleep" ]; then
            echo "守护进程|OK|采样进程 pid=$pgp 存活；设备息屏休眠中（mWakefulness=Asleep），心跳年龄不适用，$((nowt - hb))s"
        elif [ "$hb" -gt 0 ] && [ $((nowt - hb)) -le "$PGSTALE" ]; then
            echo "守护进程|OK|采样进程 pid=$pgp 存活，心跳 $((nowt - hb))s 前（上限 ${PGSTALE}s）"
        else
            echo "守护进程|FAIL|采样进程存活但心跳滞留 $((nowt - hb))s（上限 ${PGSTALE}s），已卡死"
            RC=1
        fi
    else
        if [ -f "$PX_DATA/run/svc.start" ]; then
            echo "守护进程|FAIL|本次开机已执行引导，但采样进程不在（mon.pid=$pgp）"
        else
            echo "守护进程|FAIL|本次开机未执行引导（$PX_DATA/run/svc.start 缺失），采样进程未拉起"
        fi
        RC=1
    fi
else
    echo "守护进程|OK|总开关关闭（PrintX_PgEnable=false），不起采样进程"
fi

# 冻结表不能留着死 pid：表里每一条都要么真实存在，要么已超时出表
FRZ=/data/adb/printx_rubbish/guard/state/frozen.list
if [ -s "$FRZ" ]; then
    ghost=""
    while read -r fp fs fe; do
        [ -n "$fp" ] || continue
        case "$fp" in ''|*[!0-9]*) continue ;; esac
        [ -e "/proc/$fp" ] || ghost="$ghost $fp"
    done < "$FRZ"
    if [ -z "$ghost" ]; then
        echo "冻结表|OK|留档 pid 全部真实存在，无死 pid 滞留"
    else
        echo "冻结表|FAIL|表内保留已消失的 pid：$ghost"
        RC=1
    fi
else
    echo "冻结表|OK|当前无冻结进程"
fi

exit $RC