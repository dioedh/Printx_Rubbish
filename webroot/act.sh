#!/system/bin/sh
# WebUI 动作执行：一次 exec 完成「执行动作 + 输出状态 + 输出日志」，避免多次同步调用卡顿
# 输出：<状态KV，| 分隔>@@LOG@@<日志尾部，行间 | 分隔>
# 作者：Delete&
export PATH="/system/bin:/system/xbin:/system/sbin:/sbin:/data/adb/magisk:/data/adb/magisk/busybox:$PATH"
MOD=/data/adb/modules/printx_rubbish
CONF=/data/media/0/Android/PrintX/清理垃圾

case "$1" in
  clean)    /system/bin/sh "$MOD/printx.sh" clean >/dev/null 2>&1 ;;
  dry)      /system/bin/sh "$MOD/printx.sh" dry >/dev/null 2>&1 ;;
  mem)      /system/bin/sh "$MOD/printx.sh" mem >/dev/null 2>&1 ;;
  purge)    /system/bin/sh "$MOD/printx.sh" purge all >/dev/null 2>&1 ;;
  repo-on)  /system/bin/sh "$MOD/printx.sh" on >/dev/null 2>&1 ;;
  repo-off) /system/bin/sh "$MOD/printx.sh" off >/dev/null 2>&1 ;;
esac

ver=$(sed -n 's/^version=//p' "$MOD/module.prop" 2>/dev/null | head -1)
code=$(sed -n 's/^versionCode=//p' "$MOD/module.prop" 2>/dev/null | head -1)
crond=$(ps -A -o args 2>/dev/null | grep "crond -c $MOD/cron.d" | grep -v grep | wc -l | tr -d ' ')
watch=$(ps -A -o args 2>/dev/null | grep "printx.sh watch" | grep -v grep | wc -l | tr -d ' ')
idmap=$(ls -1 /data/resource-cache 2>/dev/null | grep -c 'idmap$')
repo=$(grep -m1 '^PrintX_RepoKey=' "$CONF/配置文件.conf" 2>/dev/null | sed 's/^[^=]*=//')
dry=$(grep -m1 '^PrintX_DryRun=' "$CONF/配置文件.conf" 2>/dev/null | sed 's/^[^=]*=//')
trashn=$(ls "$CONF/.trash" 2>/dev/null | wc -l | tr -d ' ')
trashmb=$(du -sm "$CONF/.trash" 2>/dev/null | awk '{print $1}')
lastline=$(head -c 600 "$CONF/最近一次.txt" 2>/dev/null | tr '\n' '|')
log=$(tail -n 12 "$CONF/Clear.log" 2>/dev/null | tr '\n' '|')

printf '%s\n' "VER=$ver|CODE=$code|DRY=${dry:-false}|CROND=$crond|WATCH=$watch|IDMAP=$idmap|REPO=${repo:-未设置}|TRASHN=$trashn|TRASHMB=${trashmb:-0}|LAST=$lastline@@LOG@@$log"
