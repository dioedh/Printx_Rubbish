#!/system/bin/sh
# 清理守护 — Magisk「操作」按钮壳
# 点一下就跑一轮清理，然后把结果回显在管理器里。没有页面、不唤起浏览器。
# 作者：Delete&

DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
[ -n "$DIR" ] || DIR=/data/adb/modules/printx_rubbish
exec sh "$DIR/printx.sh" action
