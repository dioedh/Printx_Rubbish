#!/system/bin/sh
# ---------------------------------------------------------------------------
# 缓存与空目录清理 — 功能验收脚本
# 输出格式（check.ps1 静态扫描的就是这个字面格式，勿改成变量拼接）：
#   名称|OK|说明   或   名称|FAIL|说明
# 全部只读，不改系统状态，安装后可直接跑。
# ---------------------------------------------------------------------------

: "${MODDIR:=${0%/*}}"
: "${MODPATH:=$MODDIR}"
M="$MODDIR"
CONF="/data/media/0/Android/PrintX/清理垃圾"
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

N=$(grep -c '^PrintX_' "$CONF/配置文件.conf" 2>/dev/null)
[ -n "$N" ] || N=0
if [ "$N" -ge 37 ]; then
    echo "配置键完整|OK|配置文件有 $N 个 PrintX_ 键（下限 37）"
else
    echo "配置键完整|FAIL|只有 $N 个 PrintX_ 键，低于 37"
    RC=1
fi

if [ -d "$CONF/.trash" ]; then
    echo "回收站路径|OK|$CONF/.trash 存在，删除可回滚"
else
    echo "回收站路径|FAIL|$CONF/.trash 缺失，删除无法回滚"
    RC=1
fi

if grep -qs 'printx.sh clean' "$M/cron.d/root"; then
    echo "定时任务|OK|cron.d/root 含每小时 clean"
else
    echo "定时任务|FAIL|cron.d/root 缺 clean 行，不会自动清理"
    RC=1
fi

if sh "$M/webroot/state.sh" 2>/dev/null | grep -q 'VER='; then
    echo "状态输出|OK|state.sh 可输出 VER= 供 WebUI 读取"
else
    echo "状态输出|FAIL|state.sh 无 VER= 输出"
    RC=1
fi

if grep -q 'resource-cache' "$M/printx.sh" 2>/dev/null; then
    echo "安全红线|OK|resource-cache 硬保护仍在代码中"
else
    echo "安全红线|FAIL|resource-cache 硬保护丢失，存在误删风险"
    RC=1
fi

exit $RC
