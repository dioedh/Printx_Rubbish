#!/system/bin/sh
# 缓存与空目录清理 — 开机引导壳
# Magisk/KernelSU 只认模块根目录的 service.sh，所以这里只做转发，
# 实际逻辑全部在 printx.sh（合并后的单一脚本）。
# 作者：Delete&

DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
[ -n "$DIR" ] || DIR=/data/adb/modules/printx_rubbish

# 动态检测打点：verify.ps1 用 run/svc.start 判定开机段是否真的执行过。
# 本脚本末尾 exec 进常驻进程，不会再执行后续语句，故只写 start。
mkdir -p "$DIR/run" 2>/dev/null
echo "$(date +%s)" > "$DIR/run/svc.start" 2>/dev/null

exec sh "$DIR/printx.sh" service
