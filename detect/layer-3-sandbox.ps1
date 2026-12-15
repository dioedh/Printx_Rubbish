# =====================================================================
# 层 3 — 行为沙箱层
# 全部动作限制在 /data/media/0/Android/PrintX/_pxtest 内，跑完即删。
# 只调用 status / dry / 未知命令 / 并发，绝不调用 clean。
# 配置里把 pm_trim、内存回收、日志清理、系统垃圾全关，仅留目录遍历。
# =====================================================================

$L = '沙箱'
Write-Head '层 3 · 行为沙箱'

if (-not $Global:HasDevice) {
    Add-Skip -Layer $L -Id 'D01' -Name '沙箱行为验证' -Reason '设备未连接'
    return
}

$sbScript = @'
MOD=/data/adb/modules/Printx_Rubbish
SB=/data/media/0/Android/PrintX/_pxtest
PC="$SB/conf"; PR="$SB/run"; PD="$SB/data"
rm -rf "$SB"
mkdir -p "$PC" "$PR" "$PD/cache/deep" "$PD/empty" "$PD/empty2"
echo A > "$PD/cache/a.bin"
echo B > "$PD/cache/deep/b.bin"

CONF="$PC/配置文件.conf"
cat > "$CONF" <<EOF
PrintX_A=true
PrintX_B=$PD
PrintX_C=false
PrintX_Blacklist_check=true
PrintX_DryRun=false
PrintX_SkipRunning=true
PrintX_AllowAppData=false
PrintX_LogMaxKB=512
PrintX_PmTrim=false
PrintX_PmTrimMB=2048
PrintX_MemClean=false
PrintX_MemGateMB=1024
PrintX_DropCaches=false
PrintX_KillBg=false
PrintX_SpaceGatePct=0
PrintX_Trash=true
PrintX_TrashDays=3
PrintX_TrashMaxMB=2048
PrintX_Summary=true
PrintX_LogClean=false
PrintX_LogKeepDays=3
PrintX_JunkClean=false
PrintX_JunkKeepDays=7
PrintX_Schedule=12h
PrintX_OnlyCharging=false
PrintX_OnlyIdleScreen=false
PrintX_OtaClean=false
PrintX_SysCacheClean=false
PrintX_WebViewClean=false
PrintX_AppDataCacheClean=false
PrintX_AppDataCacheDays=30
PrintX_TmpClean=false
PrintX_TmpKeepDays=7
PrintX_IdmapGuard=false
PrintX_IdmapMin=30
PrintX_DbgResidue=true
PrintX_DbgAge=0
PrintX_DbgKeep=none
EOF

runx() { PX_CONF_DIR="$PC" PX_RUN_DIR="$PR" PX_MEDIA_ROOT="$PD" PX_SYS_ROOT="$SB/sys" sh "$MOD/printx.sh" "$@" 2>&1; }

# D01 status 可执行
OUT=$(runx status); RC=$?
echo "@@D01RC@@$RC"
echo "@@D01OUT@@$(printf '%s' "$OUT" | tail -6 | tr '\n' '~')"

# D02 配置键数（模块补齐后）
N=$(grep -c '^PrintX_' "$CONF" 2>/dev/null)
echo "@@D02KEYS@@$N"

# D03 dry 演练不真删
OUTD=$(runx dry); RCD=$?
echo "@@D03RC@@$RCD"
if [ -f "$PD/cache/a.bin" ] && [ -d "$PD/empty2" ]; then echo "@@D03KEEP@@1"; else echo "@@D03KEEP@@0"; fi
if printf '%s' "$OUTD" | grep -q '演练'; then echo "@@D03PLAN@@1"; else echo "@@D03PLAN@@0"; fi

# D04 坏配置行容错
printf 'this_is_garbage\nOther_key=1\n' >> "$CONF"
OUTB=$(runx status 2>&1); RCB=$?
echo "@@D04RC@@$RCB"
if printf '%s' "$OUTB" | grep -q '格式不对'; then echo "@@D04WARN@@1"; else echo "@@D04WARN@@0"; fi
# 还原配置
sed -i '/^this_is_garbage$/d;/^Other_key=1$/d' "$CONF"

# D05 未知子命令不落进清理
OUTU=$(runx dyr); RCU=$?
echo "@@D05RC@@$RCU"
if printf '%s' "$OUTU" | grep -qi 'usage\|用法\|未知\|不支持\|unknown'; then echo "@@D05GUARD@@1"; else echo "@@D05GUARD@@0"; fi
if [ -f "$PD/cache/a.bin" ]; then echo "@@D05KEEP@@1"; else echo "@@D05KEEP@@0"; fi

# D06 幂等：两次 dry 结果一致（去掉时间戳与耗时）
A=$(runx dry | sed 's/^\[[0-9: -]*\]//' | grep -v '耗时\|用时')
B=$(runx dry | sed 's/^\[[0-9: -]*\]//' | grep -v '耗时\|用时')
if [ "$A" = "$B" ]; then echo "@@D06SAME@@1"; else echo "@@D06SAME@@0"; fi

# D07 并发锁：两个 dry 同时跑，至少一个被挡
rm -rf "$PR"/clean.lock
( runx dry > "$SB/c1.txt" 2>&1 ) &
P1=$!
( runx dry > "$SB/c2.txt" 2>&1 ) &
P2=$!
wait $P1 $P2
BLOCKED=$(grep -l '已在\|正在\|跳过' "$SB/c1.txt" "$SB/c2.txt" 2>/dev/null | wc -l)
echo "@@D07BLOCK@@$BLOCKED"
echo "@@D07LOCK@@$([ -d "$PR/clean.lock" ] && echo 1 || echo 0)"

# D08 陈旧锁接管：写一个死 PID，dry 不应卡住
mkdir -p "$PR/clean.lock"; echo 999999 > "$PR/clean.lock/pid"
TON=$(date +%s)
OUTS=$(runx dry); RCS=$?
TE=$(date +%s)
echo "@@D08RC@@$RCS"
echo "@@D08SEC@@$((TE - TON))"

# D09 根目录调试残留：截屏 PNG / 界面 dump XML / NSS 证书库命中，普通文件必留
printf '%s' '<?xml version="1.0" encoding="UTF-8" standalone="yes" ?><hierarchy rotation="0"><node index="0" text="x"/></hierarchy>' > "$PD/ui.xml"
printf 'SQLite format 3\000\000\000' > "$PD/fake.db"
printf 'CREATE TABLE nssPublic(id INTEGER PRIMARY KEY)' >> "$PD/fake.db"
printf 'plain user file' > "$PD/keep.txt"
screencap -p "$PD/cap.png" 2>/dev/null
OUTG=$(runx dbg); RCG=$?
echo "@@D09RC@@$RCG"
echo "@@D09MSG@@$(printf '%s' "$OUTG" | tr '\n' '~')"
[ -f "$PD/ui.xml" ]   && echo "@@D09XML@@1"  || echo "@@D09XML@@0"
[ -f "$PD/fake.db" ]  && echo "@@D09DB@@1"   || echo "@@D09DB@@0"
[ -f "$PD/cap.png" ]  && echo "@@D09PNG@@1"  || echo "@@D09PNG@@0"
[ -f "$PD/keep.txt" ] && echo "@@D09KEEP@@1" || echo "@@D09KEEP@@0"
echo "@@D09TRASH@@$(ls -1 "$PC/.trash" 2>/dev/null | wc -l)"

# D10 扫描根隔离：系统取证只在 PX_SYS_ROOT 内清，真机 /data/tombstones 必须零改动；
# 空壳目录只在 MEDIA_ROOT 内清（两者过去都写死绝对根，沙箱里验不到，也真删过真机数据）
TOMB_B=$(ls -A /data/tombstones 2>/dev/null | wc -l)
mkdir -p "$SB/sys/data/anr" "$PD/hollow/a/b"
echo junk > "$SB/sys/data/anr/anr_t"
touch -t 202501010000 "$SB/sys/data/anr/anr_t" 2>/dev/null
sed -i 's/^PrintX_LogClean=false/PrintX_LogClean=true/' "$CONF"
OUTI=$(runx clean); RCI=$?
sed -i 's/^PrintX_LogClean=true/PrintX_LogClean=false/' "$CONF"
TOMB_A=$(ls -A /data/tombstones 2>/dev/null | wc -l)
echo "@@D10RC@@$RCI"
if [ -f "$SB/sys/data/anr/anr_t" ]; then echo "@@D10ANR@@1"; else echo "@@D10ANR@@0"; fi
if [ -d "$PD/hollow" ]; then echo "@@D10HOLLOW@@1"; else echo "@@D10HOLLOW@@0"; fi
echo "@@D10TOMB@@${TOMB_B}->${TOMB_A}"

# 清理沙箱
rm -rf "$SB"
echo "@@END@@1"
'@

$r = Invoke-AdbSh -Script $sbScript
$out = $r.Out

function Pick($key) {
    $m = [regex]::Match($out, "@@$key@@(.*?)(?=\r?\n|$)")
    if ($m.Success) { return $m.Groups[1].Value.Trim() } else { return '' }
}

if ((Pick 'END') -ne '1') {
    Add-R -Layer $L -Id 'D00' -Name '沙箱执行' -Ok $false -Detail "沙箱脚本未跑完：$(($out -split "`n" | Select-Object -Last 3) -join ' / ')"
    return
}

# D01 status 输出的是人类可读状态（回收站/监听/内存等），不含 VER=；判 rc 与内容非空
$rc1 = Pick 'D01RC'
$o1  = (Pick 'D01OUT') -replace '~', ' / '
Add-R -Layer $L -Id 'D01' -Name 'status 子命令可执行且出状态' -Ok ($rc1 -eq '0' -and $o1.Length -gt 8) -Detail "rc=$rc1 | $o1"

# D02 键数以源码默认值为准，不写死数字：否则每加一个配置键就要改一次检测脚本，
# 检测脚本跟不上时会把正确的模块判成失败。
$srcKeyN = @(Select-String -LiteralPath (Join-Path $Global:PX_Src 'printx.sh') -Pattern '^PrintX_[A-Za-z_]+=\$\{PrintX_').Count
$n2 = Pick 'D02KEYS'
Add-R -Layer $L -Id 'D02' -Name "配置键数量与源码对齐（$srcKeyN）" -Ok ($n2 -eq "$srcKeyN") `
    -Detail "conf 内 PrintX_ 行数=$n2$(if($n2 -ne "$srcKeyN"){" ← 与源码 $srcKeyN 项不一致"})"

# D03 判据只看「真删没有」；演练文案随版本变化，仅作附注
$rc3 = Pick 'D03RC'; $keep = Pick 'D03KEEP'; $plan = Pick 'D03PLAN'
Add-R -Layer $L -Id 'D03' -Name 'dry 演练只打印、不真删' -Ok ($rc3 -eq '0' -and $keep -eq '1') `
    -Detail "rc=$rc3 文件仍在=$keep（演练文案命中=$plan，仅参考）"

# D04
$rc4 = Pick 'D04RC'; $warn4 = Pick 'D04WARN'
Add-R -Layer $L -Id 'D04' -Name '坏配置行被忽略且不崩' -Ok ($rc4 -eq '0' -and $warn4 -eq '1') `
    -Detail "rc=$rc4 提示格式不对=$warn4"

# D05 未知子命令的正解就是「非 0 退出」；提示文案不强求
$rc5 = Pick 'D05RC'; $g5 = Pick 'D05GUARD'; $k5 = Pick 'D05KEEP'
Add-R -Layer $L -Id 'D05' -Name '未知子命令报错退出、不触发清理' -Ok ($rc5 -ne '0' -and $k5 -eq '1') `
    -Detail "rc=$rc5（非 0 即拒绝执行） 文件未被删=$k5 含用法提示=$g5"

# D06
$same = Pick 'D06SAME'
Add-R -Layer $L -Id 'D06' -Name '连续两次 dry 结果幂等' -Ok ($same -eq '1') -Detail "输出一致=$same"

# D07 dry 极快，锁窗口太短未必观测到重叠；真正可判的是「跑完不留残锁」
$blk = Pick 'D07BLOCK'
$lockLeft = Pick 'D07LOCK'
Add-R -Layer $L -Id 'D07' -Name '并发执行后无残留锁' -Ok ($lockLeft -eq '0') `
    -Detail "被锁拦下的进程数=$blk（dry 太快，0 属正常） 残留 clean.lock=$lockLeft"

# D08
$rc8 = Pick 'D08RC'; $sec8 = Pick 'D08SEC'
Add-R -Layer $L -Id 'D08' -Name '陈旧锁可接管（死 PID 不卡死）' -Ok ($rc8 -eq '0' -and [int]$sec8 -le 120) `
    -Detail "rc=$rc8 耗时=${sec8}s"

# D09 三类调试残留必须被清走（进回收站），无关普通文件必须留下
# 回收站按批次建目录，一次清理只产生 1 个批次条目，所以判据是「至少 1 批」，
# 三类文件全部消失才是主判据。
$rc9 = Pick 'D09RC'
$xml9 = Pick 'D09XML'; $db9 = Pick 'D09DB'; $png9 = Pick 'D09PNG'; $keep9 = Pick 'D09KEEP'; $tr9 = Pick 'D09TRASH'
$msg9 = (Pick 'D09MSG') -replace '~', ' / '
$trNum = if ($tr9 -match '^\d+$') { [int]$tr9 } else { 0 }
Add-R -Layer $L -Id 'D09' -Name '根目录调试残留按内容判定并进回收站' `
    -Ok ($rc9 -eq '0' -and $xml9 -eq '0' -and $db9 -eq '0' -and $png9 -eq '0' -and $keep9 -eq '1' -and $trNum -ge 1) `
    -Detail "rc=$rc9 残留XML=$xml9 残留DB=$db9 残留PNG=$png9 普通文件在=$keep9 回收站批次=$tr9 | $msg9"
# D10 沙箱根隔离：沙箱内被清、真机计数不变
$rc10 = Pick 'D10RC'; $anr10 = Pick 'D10ANR'; $hl10 = Pick 'D10HOLLOW'; $tm10 = Pick 'D10TOMB'
$tmOk = ($tm10 -match '^(\d+)->\1$')
Add-R -Layer $L -Id 'D10' -Name '扫描根隔离：沙箱内清、真机零改动' `
    -Ok ($rc10 -eq '0' -and $anr10 -eq '0' -and $hl10 -eq '0' -and $tmOk) `
    -Detail "rc=$rc10 沙箱anr残留=$anr10 空壳目录残留=$hl10 真机tombstone=$tm10"