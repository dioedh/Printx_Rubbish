#!/system/bin/sh
# 输出 Clear.log 尾部（压成单行，| 分隔），供 WebUI 动作后展示「跳过原因/清理明细」
# 说明：KsuWebUI 的 exec() 只保留最后一行，故必须单行输出。
# 作者：Delete&
export PATH="/system/bin:/system/xbin:/system/sbin:/sbin:/data/adb/magisk:/data/adb/magisk/busybox:$PATH"
CONF=/data/media/0/Android/PrintX/清理垃圾
tail -n 14 "$CONF/Clear.log" 2>/dev/null | tr '\n' '|'
