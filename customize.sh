#!/system/bin/sh
# 缓存与空目录清理— 安装脚本
# 作者：Delete&

ui_print "- 缓存与空目录清理"
ui_print "- 作者：Delete&"

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/printx.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/customize.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm_recursive "$MODPATH/cron.d" 0 0 0755 0644
set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644
set_perm "$MODPATH/webroot/act.sh" 0 0 0755
set_perm "$MODPATH/webroot/state.sh" 0 0 0755
set_perm "$MODPATH/webroot/lastlog.sh" 0 0 0755

mkdir -p /data/media/0/Android/PrintX/清理垃圾 2>/dev/null
chmod 755 /data/media/0/Android/PrintX /data/media/0/Android/PrintX/清理垃圾 2>/dev/null

ui_print "- 配置文件位于 /data/media/0/Android/PrintX/清理垃圾/"
ui_print "- 默认仅清理缓存；应用数据目录受保护"
