#!/system/bin/sh
# 缓存与空目录清理 — 开机引导壳
# Magisk/KernelSU 只认模块根目录的 service.sh，所以这里只做转发，
# 实际逻辑全部在 printx.sh（合并后的单一脚本）。
# 作者：Delete&

DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
[ -n "$DIR" ] || DIR=/data/adb/modules/Printx_Rubbish
exec sh "$DIR/printx.sh" service
