#!/system/bin/sh
# idmap 守卫
# /data/resource-cache 下的 idmap 是 zygote fork 新进程时必须打开的资源覆盖映射。
# 运行时被清空会让 zygote 直接 SIGABRT，所有新应用都起不来（v1.3.25 事故）。
# 本脚本幂等：数量正常立即退出；缺失则按 dumpsys overlay 清单重建。
# 不做任何删除动作。

MODULE_PATH=${MODULE_PATH:-/data/adb/modules/Printx_Rubbish}
CONF_DIR="/data/media/0/Android/PrintX/清理垃圾"
CONF_file="$CONF_DIR/配置文件.conf"
LOG_file="$CONF_DIR/Clear.log"
GUARD_LOG="$CONF_DIR/IdmapGuard.log"

[ -f "$CONF_file" ] && . "$CONF_file"

GUARD=${PrintX_IdmapGuard:-true}
MIN=${PrintX_IdmapMin:-30}
QUIET=0
[ "$1" = "--quiet" ] && QUIET=1

mklog() { mkdir -p "$CONF_DIR" 2>/dev/null; }
glog()  { mklog; echo "$(date '+%F %T') $1" >> "$GUARD_LOG"; [ "$QUIET" = "1" ] || echo "$1"; }
clog()  { mklog; echo "$(date '+%F %T') $1" >> "$LOG_file"; }

[ "$GUARD" = "true" ] || { [ "$QUIET" = "1" ] || echo "idmap 守卫：已关闭"; exit 0; }

D=/data/resource-cache
cur=0
if [ -d "$D" ]; then
    cur=$(ls -1 "$D" 2>/dev/null | grep -c 'idmap$')
fi

# 快速路径：上次校验记录的应有数量（.idmapguard.n）比当前数量少/相等，说明没缺，直接退出。
# 但每 24 小时强制完整校验一次：系统 OTA 后 overlay 清单可能变多，
# 只比数量会漏检（清单 34 个而缓存记 31 个时，31 >= 31 会误判正常）。
CACHE="$CONF_DIR/.idmapguard.n"
STAMP="$CONF_DIR/.idmapguard.ts"
EXPECT=$(cat "$CACHE" 2>/dev/null)
LAST=$(cat "$STAMP" 2>/dev/null)
NOW=$(date +%s)
FORCE=1
if [ -n "$LAST" ]; then
    case "$LAST" in
        ''|*[!0-9]*) FORCE=1 ;;
        *) [ $((NOW - LAST)) -lt 86400 ] && FORCE=0 ;;
    esac
fi
if [ "$FORCE" = "0" ] && [ -n "$EXPECT" ] && [ "$cur" -ge "$EXPECT" ]; then
    [ "$QUIET" = "1" ] || echo "idmap 守卫：正常（${cur} 个）"
    exit 0
fi

# 逐项精确校验：清单里每一个 idmap 都要在，缺哪个补哪个。
# （不用「数量 ≥ 阈值就跳过」的门控——缺 1 个时数量仍可能达标，会漏检。）
RAW="$CONF_DIR/.idmapguard.raw"
mkdir -p "$CONF_DIR" 2>/dev/null
if ! dumpsys overlay > "$RAW" 2>/dev/null || [ ! -s "$RAW" ]; then
    rm -f "$RAW" 2>/dev/null
    if [ "$cur" -ge "$MIN" ]; then
        [ "$QUIET" = "1" ] || echo "idmap 守卫：dumpsys 不可用，按数量判断正常（${cur} 个）"
    else
        glog "dumpsys overlay 不可用且 idmap 仅 ${cur} 个 < ${MIN}，无法自动重建"
        clog "idmap 守卫：清单不可得且仅 ${cur} 个 idmap，请手动重建"
    fi
    exit 0
fi

ok=0
bad=0
tgt=""
path=""
state=""
while IFS= read -r ln; do
    case "$ln" in
        "  mTargetPackageName"*) tgt=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
        "  mBaseCodePath"*) path=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
        "  mState"*) state=$(printf '%s' "$ln" | sed 's/^[^:]*: //') ;;
        "}"*)
            if [ "$state" = "STATE_ENABLED" ] && [ -n "$tgt" ] && [ -n "$path" ]; then
                case "$path" in
                    *.frro) : ;;
                    *)
                        if [ "$tgt" = "android" ]; then
                            tapk=/system/framework/framework-res.apk
                        else
                            tapk=$(pm path "$tgt" 2>/dev/null | head -1 | sed 's/^package://')
                        fi
                        if [ -f "$tapk" ] && [ -f "$path" ]; then
                            enc=$(printf '%s' "$path" | sed 's|^/||; s|/|@|g')
                            out="$D/${enc}@idmap"
                            if [ ! -f "$out" ]; then
                                if idmap2 create --target-apk-path "$tapk" --overlay-apk-path "$path" \
                                        --idmap-path "$out" --ignore-overlayable >/dev/null 2>&1; then
                                    ok=$((ok + 1))
                                else
                                    bad=$((bad + 1))
                                fi
                            fi
                        fi
                        ;;
                esac
            fi
            tgt=""; path=""; state=""
            ;;
    esac
done < "$RAW"
rm -f "$RAW" 2>/dev/null

chown system:system "$D"/*@idmap 2>/dev/null
chmod 644 "$D"/*@idmap 2>/dev/null
restorecon -R "$D" 2>/dev/null || chcon u:object_r:resourcecache_data_file:s0 "$D"/*@idmap 2>/dev/null

now=$(ls -1 "$D" 2>/dev/null | grep -c 'idmap$')
[ "$now" -gt 0 ] && echo "$now" > "$CACHE" 2>/dev/null
date +%s > "$STAMP" 2>/dev/null
if [ "$ok" -eq 0 ] && [ "$bad" -eq 0 ]; then
    [ "$QUIET" = "1" ] || echo "idmap 守卫：正常（${now} 个，清单逐项校验通过）"
else
    glog "重建完成：新建 ${ok} 个，失败 ${bad} 个，现有 ${now} 个"
    clog "idmap 守卫：新建 ${ok} 个（失败 ${bad}），现有 ${now} 个"
    [ "$QUIET" = "1" ] && echo "补齐 ${ok} 个（失败 ${bad}），现有 ${now}"
fi
exit 0
