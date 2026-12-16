#!/system/bin/sh
# 清理守护— 安装脚本
# 作者：Delete&

ui_print "- 清理守护"
ui_print "- 作者：Delete&"

# 旧版 id 是大写 Printx_Rubbish，新 id 为 printx_rubbish，在设备上是两个不同目录。
# 不清理就会新旧并存，这里先杀掉旧目录拉起的进程，再整目录移除。
_OLD=/data/adb/modules/Printx_Rubbish
if [ -d "$_OLD" ]; then
    for _pid in $(ps -A -o pid,args 2>/dev/null | grep "$_OLD/" | grep -v grep | awk '{print $1}'); do
        kill -9 "$_pid" 2>/dev/null
    done
    rm -rf "$_OLD" 2>/dev/null
    ui_print "- 已清理旧版模块目录 $_OLD（id 已改为小写）"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/printx.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/customize.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/verify.sh" 0 0 0755
set_perm_recursive "$MODPATH/cron.d" 0 0 0755 0644

# v1.8.9 之前运行期数据放在固定名 /data/adb/PrintX，不符合骨架 R08
# （运行期产物只许占 /data/adb/<id>/，且 verify.ps1 按该路径找打点）。
# 新版全部改到 /data/adb/<id>；旧目录只有锁/采样/冻结表这类运行态数据，直接清掉。
_ID=${MODPATH##*/}
[ -n "$_ID" ] || _ID=printx_rubbish
if [ -d /data/adb/PrintX ]; then
    rm -rf /data/adb/PrintX 2>/dev/null
    ui_print "- 运行目录已迁移：/data/adb/PrintX -> /data/adb/$_ID"
fi
mkdir -p "/data/adb/$_ID/run" 2>/dev/null

_CONFDIR=/data/media/0/Android/PrintX/清理垃圾
mkdir -p "$_CONFDIR" 2>/dev/null
chmod 755 /data/media/0/Android/PrintX "$_CONFDIR" 2>/dev/null

# 生成默认配置并补齐新增键：无条件跑一次 status。
# 只在"文件不存在"时跑的话，老用户升级上来配置文件已存在，14 个守护键永远补不进去，
# 验收会一直报"配置键低于源码默认值"。
sh "$MODPATH/printx.sh" status >/dev/null 2>&1

# 本次改版：外部大缓存默认由关闭改为开启。模块无 UI，老配置里遗留的 false 是旧包默认
# 写入、并非用户手动设置，这里一次性翻回新默认 true；已是 true 或未写则不动。
_CF="$_CONFDIR/配置文件.conf"
if [ -f "$_CF" ] && grep -q "^PrintX_AppDataCacheClean=false" "$_CF" 2>/dev/null; then
    sed -i 's/^PrintX_AppDataCacheClean=false/PrintX_AppDataCacheClean=true/' "$_CF" 2>/dev/null
    ui_print "- 外部大缓存开关已按新默认开启"
fi

# 本次改版：/data/local/tmp 超期清理由关闭改为开启。同样属旧包默认写入的 false，
# 一次性翻回 true；用户显式写过 false 也一并翻正——模块无 UI，false 只可能来自旧默认。
if [ -f "$_CF" ] && grep -q "^PrintX_TmpClean=false" "$_CF" 2>/dev/null; then
    sed -i 's/^PrintX_TmpClean=false/PrintX_TmpClean=true/' "$_CF" 2>/dev/null
    ui_print "- /data/local/tmp 超期清理已按新默认开启"
fi

# 回收站下线 + 外部缓存去天数：清掉老配置里已废弃的键，避免残留键干扰配置键闭环。
for _k in PrintX_Trash PrintX_TrashDays PrintX_TrashMaxMB PrintX_AppDataCacheDays; do
    grep -q "^$_k=" "$_CF" 2>/dev/null && sed -i "/^$_k=/d" "$_CF" 2>/dev/null
done

# 回收站已下线：清掉旧包遗留的 .trash 目录（历史可还原项，不再保留）
rm -rf "$_CONFDIR/.trash" 2>/dev/null

# 进程守护已并入本模块：旧的独立 ProcGuard 模块整目录移除。
# 先把旧配置里 14 个调参接续到本模块配置（只补缺失键，不覆盖已有值），再删目录——
# 用户调过的阈值不能因为"模块合并"就悄悄回到默认。
_PGOLD=/data/adb/modules/procguard
_PGDATA=/data/adb/procguard
if [ -d "$_PGOLD" ] || [ -d "$_PGDATA" ]; then
    for _pid in $(ps -A -o pid,args 2>/dev/null | grep -E "$_PGOLD/|$_PGDATA/|procguard\.sh" | grep -v grep | awk '{print $1}'); do
        kill -9 "$_pid" 2>/dev/null
    done
    _CF="$_CONFDIR/配置文件.conf"
    _mig=0
    if [ -s "$_PGDATA/config.conf" ] && [ -f "$_CF" ]; then
        _PAIRS="INTERVAL:PgInterval HIT_WINDOWS:PgHitWindows CPU_PCT:PgCpuPct"
        _PAIRS="$_PAIRS ENABLE:PgEnable DO_RENICE:PgRenice DO_FREEZE:PgFreeze"
        _PAIRS="$_PAIRS DO_KILL_APP:PgKillApp FG_EXEMPT_ADJ:PgFgAdj DRY_RUN:PgDryRun"
        _PAIRS="$_PAIRS KILL_CAP_HOUR:PgKillCap MAX_ACTIONS:PgMaxActions"
        _PAIRS="$_PAIRS FREEZE_TTL:PgFreezeTtl LOG_MAX_KB:PgLogMaxKB LOG_KEEP:PgLogKeep"
        for _pair in $_PAIRS; do
            _ok=${_pair%%:*}
            _nk=${_pair#*:}
            _v=$(grep "^$_ok=" "$_PGDATA/config.conf" 2>/dev/null | head -1 | cut -d= -f2)
            [ -n "$_v" ] || continue
            case "$_ok" in
                ENABLE|DO_RENICE|DO_FREEZE|DO_KILL_APP|DRY_RUN)
                    case "$_v" in
                        1) _v=true ;;
                        0) _v=false ;;
                    esac
                    ;;
            esac
            grep -q "^PrintX_$_nk=" "$_CF" 2>/dev/null && continue
            printf 'PrintX_%s=%s\n' "$_nk" "$_v" >> "$_CF" 2>/dev/null
            _mig=$((_mig + 1))
        done
        [ "$_mig" -gt 0 ] && ui_print "- 已接续旧 ProcGuard 调参 $_mig 项"
    fi
    rm -rf "$_PGOLD" "$_PGDATA" 2>/dev/null
    ui_print "- 已移除旧独立模块 ProcGuard（功能已并入本模块）"
fi

ui_print "- 配置文件位于 $_CONFDIR/"
ui_print "- 默认仅清理缓存；应用数据目录受保护"
ui_print "- 进程守护默认开启：每 3 分钟（180 秒）只读采样 /proc，前台应用永远豁免"
