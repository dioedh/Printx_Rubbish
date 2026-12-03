#!/system/bin/sh
# 缓存与空目录清理 — WebUI 状态输出（单行 KEY=VALUE，| 分隔）
# 说明：KsuWebUI 的 exec() 只保留最后一行输出，故整份状态必须压成一行。
# 作者：Delete&
export PATH="/system/bin:/system/xbin:/system/sbin:/sbin:/data/adb/magisk:/data/adb/magisk/busybox:$PATH"
MOD=/data/adb/modules/Printx_Rubbish
CONF=/data/media/0/Android/PrintX/清理垃圾

ver=$(sed -n 's/^version=//p' "$MOD/module.prop" 2>/dev/null | head -1)
code=$(sed -n 's/^versionCode=//p' "$MOD/module.prop" 2>/dev/null | head -1)
crond=$(ps -A -o args 2>/dev/null | grep "crond -c $MOD/cron.d" | grep -v grep | wc -l | tr -d ' ')
watch=$(ps -A -o args 2>/dev/null | grep "printx.sh watch" | grep -v grep | wc -l | tr -d ' ')
idmap=$(ls -1 /data/resource-cache 2>/dev/null | grep -c 'idmap$')
repo=$(grep -m1 '^PrintX_RepoKey=' "$CONF/配置文件.conf" 2>/dev/null | sed 's/^[^=]*=//')
dry=$(grep -m1 '^PrintX_DryRun=' "$CONF/配置文件.conf" 2>/dev/null | sed 's/^[^=]*=//')
trashn=$(ls "$CONF/.trash" 2>/dev/null | wc -l | tr -d ' ')
trashmb=$(du -sm "$CONF/.trash" 2>/dev/null | awk '{print $1}')
last=$(head -c 600 "$CONF/最近一次.txt" 2>/dev/null | tr '\n' '|')

echo "VER=$ver|CODE=$code|DRY=${dry:-false}|CROND=$crond|WATCH=$watch|IDMAP=$idmap|REPO=${repo:-未设置}|TRASHN=$trashn|TRASHMB=${trashmb:-0}|LAST=$last"
