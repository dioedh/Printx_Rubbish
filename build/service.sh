#!/system/bin/sh
# 清理守护 — 开机引导壳
# Magisk/KernelSU 只认模块根目录的 service.sh，所以这里只做转发，
# 实际逻辑全部在 printx.sh（清理引擎 + 进程守护引擎同一脚本）。
# 引导要拉起四样：crond（定时清理）、watch（看护 crond 与采样进程）、
#     pg（只读采样 /proc）、pgwatch（反向看门狗，盯 watch）。
# 作者：Delete&

DIR=$(cd "$(dirname "$0")" 2>/dev/null && pwd)
[ -n "$DIR" ] || DIR=/data/adb/modules/printx_rubbish

# 生命周期打点必须写 /data/adb/<id>/run：模块目录升级时整体替换，数据会丢，
# 且 tools\verify.ps1 只认这个位置。id 从模块目录名派生，不另写一份。
_ID=${DIR#/data/adb/modules/}
_DATA=/data/adb/$_ID
mkdir -p "$_DATA/run" 2>/dev/null
echo "$(date +%s)" > "$_DATA/run/svc.start" 2>/dev/null

exec sh "$DIR/printx.sh" service
