#!/system/bin/sh
# 缓存与空目录清理 — Magisk「操作」按钮壳
# Magisk/KernelSU 只认模块根目录的 action.sh，所以这里只做转发，
# 实际逻辑全部在 printx.sh（menu = 显示状态 + 按需打开作者仓库）。
# 作者：Delete&

DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
[ -n "$DIR" ] || DIR=/data/adb/modules/Printx_Rubbish
exec sh "$DIR/printx.sh" menu
