# =====================================================================
# 层 4 — 设备运行态层（只读）
# =====================================================================

$L = '运行态'
Write-Head '层 4 · 设备运行态'

if (-not $Global:HasDevice) {
    Add-Skip -Layer $L -Id 'R01' -Name '运行态检查' -Reason '设备未连接'
    return
}

$rtScript = @'
MOD=/data/adb/modules/Printx_Rubbish
MU=/data/adb/modules_update/Printx_Rubbish
CONF="/data/media/0/Android/PrintX/清理垃圾"

echo "@@INSTALLED@@$([ -f "$MOD/module.prop" ] && echo 1 || echo 0)"
echo "@@VER@@$(grep '^version=' "$MOD/module.prop" 2>/dev/null | cut -d= -f2)"
echo "@@CODE@@$(grep '^versionCode=' "$MOD/module.prop" 2>/dev/null | cut -d= -f2)"
echo "@@MUEXIST@@$([ -d "$MU" ] && echo 1 || echo 0)"
echo "@@MUVER@@$(grep '^version=' "$MU/module.prop" 2>/dev/null | cut -d= -f2)"

CROND=$(ps -A -o pid,args 2>/dev/null | grep '[c]rond -c' | wc -l)
echo "@@CROND@@$CROND"
WATCH=$(ps -A -o pid,args 2>/dev/null | grep '[p]rintx.sh watch' | wc -l)
echo "@@WATCH@@$WATCH"
VOLK=$(ps -A -o pid,args 2>/dev/null | grep '[p]rintx.sh volkey' | wc -l)
echo "@@VOLKEY@@$VOLK"
echo "@@CRONDLINE@@$(ps -A -o pid,args 2>/dev/null | grep '[c]rond -c' | head -2 | tr '\n' '~')"

IDM=$(ls /data/resource-cache 2>/dev/null | wc -l)
echo "@@IDMAP@@$IDM"
echo "@@RCEXIST@@$([ -d /data/resource-cache ] && echo 1 || echo 0)"

if [ -f "$CONF/配置文件.conf" ]; then
  echo "@@CONF@@1"
  echo "@@CONFKEYS@@$(grep -c '^PrintX_' "$CONF/配置文件.conf")"
  echo "@@DRY@@$(grep '^PrintX_DryRun=' "$CONF/配置文件.conf" | cut -d= -f2)"
  echo "@@TRASHDAY@@$(grep '^PrintX_TrashDays=' "$CONF/配置文件.conf" | cut -d= -f2)"
else
  echo "@@CONF@@0"
fi

echo "@@TRASHN@@$(ls "$CONF/.trash" 2>/dev/null | wc -l)"
echo "@@TRASHMB@@$(du -sm "$CONF/.trash" 2>/dev/null | awk '{print $1}')"
echo "@@LOGSZ@@$(wc -c < "$CONF/Clear.log" 2>/dev/null | tr -dc '0-9')"
echo "@@LOG1SZ@@$(wc -c < "$CONF/Clear.log.1" 2>/dev/null | tr -dc '0-9')"
echo "@@LOGKB@@$(grep '^PrintX_LogMaxKB=' "$CONF/配置文件.conf" 2>/dev/null | cut -d= -f2)"
echo "@@STATUS@@$(sh "$MOD/printx.sh" status 2>/dev/null | tr '\n' '~')"
# 模块名不在这里写死：真源是 module.prop，R10 拿它比对 status 标题
echo "@@MODNAME@@$(sed -n 's/^name=//p' "$MOD/module.prop" 2>/dev/null | head -1)"
echo "@@UPTIME@@$(ps -A -o etime,args 2>/dev/null | grep '[p]rintx.sh watch' | awk '{print $1}' | head -1)"
echo "@@SCHED@@$(grep '^PrintX_Schedule=' "$CONF/配置文件.conf" 2>/dev/null | cut -d= -f2)"
echo "@@CRONLINE@@$(awk '{print $1"|"$2"|"$3"|"$4"|"$5}' "$MOD/cron.d/root" 2>/dev/null | head -1)"
echo "@@END@@1"
'@

$r = Invoke-AdbSh -Script $rtScript
$out = $r.Out

function Pick($key) {
    $m = [regex]::Match($out, "@@$key@@(.*?)(?=\r?\n|$)")
    if ($m.Success) { return $m.Groups[1].Value.Trim() } else { return '' }
}

if ((Pick 'END') -ne '1') {
    Add-R -Layer $L -Id 'R00' -Name '运行态采集' -Ok $false -Detail "采集未完成：$(($out -split "`n" | Select-Object -Last 3) -join ' / ')"
    return
}

$inst = Pick 'INSTALLED'
$dver = Pick 'VER'
$dcode = Pick 'CODE'
$locVer = ''
if ($Global:PxLocalVer) { $locVer = $Global:PxLocalVer }
Add-R -Layer $L -Id 'R01' -Name '已安装且版本与本地源一致' `
    -Ok ($inst -eq '1' -and ($locVer -eq '' -or $dver -eq $locVer)) `
    -Detail "设备 $dver/$dcode；本地 $(if($locVer){$locVer}else{'未知'})"

$mu = Pick 'MUEXIST'
$muver = Pick 'MUVER'
if ($mu -eq '1') {
    Add-R -Layer $L -Id 'R02' -Name '无待合并的 modules_update 残留' -Ok $true -Level 'INFO' `
        -Detail "modules_update 内为 $muver，等下次重启由 Magisk 合并；不重启则一直是两份"
}
else {
    Add-R -Layer $L -Id 'R02' -Name '无待合并的 modules_update 残留' -Ok $true -Detail '无残留'
}

$crond = [int](Pick 'CROND')
$cronLine = (Pick 'CRONDLINE') -replace '~', ' / '
Add-R -Layer $L -Id 'R03' -Name 'crond 单实例' -Ok ($crond -eq 1) -Detail "实例数=$crond | $cronLine"

$watch = [int](Pick 'WATCH')
$up = Pick 'UPTIME'
Add-R -Layer $L -Id 'R04' -Name 'watch 看护单实例' -Ok ($watch -eq 1) -Detail "实例数=$watch 运行时长=$up"

$volk = [int](Pick 'VOLKEY')
Add-R -Layer $L -Id 'R05' -Name 'volkey 监听单实例' -Ok ($volk -le 1) -Detail "实例数=$volk（0 表示该功能未启用，属正常）"

$idm = [int](Pick 'IDMAP')
$rcExist = Pick 'RCEXIST'
$idmapMin = 30
$confTxt = ''
$t = Invoke-Adb -Cmd "grep '^PrintX_IdmapMin=' `"$($Global:PxConfDir)/配置文件.conf`" 2>/dev/null"
if ($t.Out -match '=(\d+)') { $idmapMin = [int]$Matches[1] }
Add-R -Layer $L -Id 'R06' -Name 'resource-cache 存在且 idmap 数量达标' `
    -Ok ($rcExist -eq '1' -and $idm -ge $idmapMin) `
    -Detail "resource-cache 存在=$rcExist 条目=$idm 下限=$idmapMin"

$conf = Pick 'CONF'
$keys = Pick 'CONFKEYS'
$dry = Pick 'DRY'
$srcKeyN = @(Select-String -LiteralPath (Join-Path $Global:PX_Src 'printx.sh') -Pattern '^PrintX_[A-Za-z_]+=\$\{PrintX_').Count
Add-R -Layer $L -Id 'R07' -Name "设备配置完整（$srcKeyN 键）" -Ok ($conf -eq '1' -and $keys -eq "$srcKeyN") `
    -Detail "存在=$conf 键数=$keys 源码=$srcKeyN DryRun=$dry"

$tn = Pick 'TRASHN'
$tmb = Pick 'TRASHMB'
$statusTxt = (Pick 'STATUS') -replace '~', ' | '
$stN = ''
$stMB = ''
if ($statusTxt -match '回收站：(\d+) 批') { $stN = $Matches[1] }
if ($statusTxt -match '回收站：\d+ 批 / (\d+)MB') { $stMB = $Matches[1] }
$matchTrash = ($tn -eq $stN) -and ($tmb -eq $stMB)
Add-R -Layer $L -Id 'R08' -Name '回收站统计与 status 上报一致' -Ok $matchTrash `
    -Detail "实测 条目=$tn 体积=${tmb}MB；status 条目=$stN 体积=${stMB}MB"

$lsz = 0
if ((Pick 'LOGSZ') -match '^\d+$') { $lsz = [int](Pick 'LOGSZ') }
$l1sz = 0
if ((Pick 'LOG1SZ') -match '^\d+$') { $l1sz = [int](Pick 'LOG1SZ') }
$logkb = 512
if ((Pick 'LOGKB') -match '^\d+$') { $logkb = [int](Pick 'LOGKB') }
$limit = $logkb * 1024
Add-R -Layer $L -Id 'R09' -Name '日志未超上限' -Ok ($lsz -le $limit) `
    -Detail "Clear.log=$lsz B / 上限=$limit B；.1 轮转文件=$l1sz B"

# 判据：status 能跑出内容，且标题与 module.prop 的 name 一致。
# 这里不写死名字——名字只该在 module.prop 里有一份，改名不必改检测器。
$modName = Pick 'MODNAME'
$nameOk = ($modName -ne '') -and ($statusTxt -match [regex]::Escape($modName))
Add-R -Layer $L -Id 'R10' -Name 'status 入口可执行' -Ok $nameOk `
    -Detail "module.prop name=$modName | $statusTxt"

# R11 调度档位与 cron 表达式一致（改配置后应自动重写，不必重启）
$sched = Pick 'SCHED'
$specMap = @{
    'hourly' = '0|*|*|*|*'
    '6h'     = '0|*/6|*|*|*'
    '12h'    = '0|*/12|*|*|*'
    'daily'  = '0|4|*|*|*'
    '3d'     = '0|4|*/3|*|*'
    'weekly' = '0|4|*|*|0'
}
$expect = if ($sched -and $specMap.ContainsKey($sched)) { $specMap[$sched] } else { '0|*/12|*|*|*' }
$actual = Pick 'CRONLINE'
Add-R -Layer $L -Id 'R11' -Name '调度档位与 cron 一致' -Ok ($actual -eq $expect) `
    -Detail "配置=$sched 期望=$expect 实际=$($actual -replace '\|',' ')"