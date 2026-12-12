#!/system/bin/sh
# 缓存与空目录清理— 安装脚本
# 作者：Delete&

ui_print "- 缓存与空目录清理"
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
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/customize.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/verify.sh" 0 0 0755
set_perm_recursive "$MODPATH/cron.d" 0 0 0755 0644
set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644
set_perm "$MODPATH/webroot/act.sh" 0 0 0755
set_perm "$MODPATH/webroot/state.sh" 0 0 0755
set_perm "$MODPATH/webroot/lastlog.sh" 0 0 0755

mkdir -p /data/media/0/Android/PrintX/清理垃圾 2>/dev/null
chmod 755 /data/media/0/Android/PrintX /data/media/0/Android/PrintX/清理垃圾 2>/dev/null

ui_print "- 配置文件位于 /data/media/0/Android/PrintX/清理垃圾/"
ui_print "- 默认仅清理缓存；应用数据目录受保护"
