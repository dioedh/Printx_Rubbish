# =====================================================================
# 层 5 — 模块间冲突层（严格只读，不改任何其它模块）
# =====================================================================

$L = '冲突'
Write-Head '层 5 · 模块间冲突（只读）'

if (-not $Global:HasDevice) {
    Add-Skip -Layer $L -Id 'C01' -Name '冲突检查' -Reason '设备未连接'
    return
}

$cfScript = @'
echo "@@MODS@@$(ls /data/adb/modules 2>/dev/null | tr '\n' ',')"

OTHER=""
for m in /data/adb/modules/*; do
  n=$(basename "$m")
  [ "$n" = "Printx_Rubbish" ] && continue
  [ -d "$m/cron.d" ] && OTHER="$OTHER$n,"
done
echo "@@OTHERCRON@@$OTHER"

REF=$(grep -rl 'Printx_Rubbish' /data/adb/modules 2>/dev/null | grep -v '^/data/adb/modules/Printx_Rubbish/' | head -20 | sed 's#/data/adb/modules/##' | cut -d/ -f1 | sort -u | tr '\n' ',')
echo "@@REF@@$REF"

REF2=$(grep -rl '/data/adb/Printx_Rubbish' /data/adb/modules 2>/dev/null | grep -v '^/data/adb/modules/Printx_Rubbish/' | head -20 | sed 's#/data/adb/modules/##' | cut -d/ -f1 | sort -u | tr '\n' ',')
echo "@@REF2@@$REF2"

echo "@@PERM@@$(ls -ld /data/adb/Printx_Rubbish /data/adb/Printx_Rubbish/run 2>/dev/null | tr '\n' '~')"

CRONBIN=""
for p in $(ps -A -o pid,args 2>/dev/null | grep '[c]rond' | awk '{print $1}'); do
  CRONBIN="$CRONBIN$(readlink /proc/$p/exe 2>/dev/null),"
done
echo "@@CRONBIN@@$CRONBIN"

echo "@@IPT@@$(iptables -t nat -S 2>/dev/null | grep -ci printx)"
echo "@@FROZEN@@$(dumpsys activity processes 2>/dev/null | grep -c 'printx' )"
echo "@@END@@1"
'@

$r = Invoke-AdbSh -Script $cfScript
$out = $r.Out

function Pick($key) {
    $m = [regex]::Match($out, "@@$key@@(.*?)(?=\r?\n|$)")
    if ($m.Success) { return $m.Groups[1].Value.Trim() } else { return '' }
}

if ((Pick 'END') -ne '1') {
    Add-R -Layer $L -Id 'C00' -Name '冲突采集' -Ok $false -Detail "采集未完成：$(($out -split "`n" | Select-Object -Last 3) -join ' / ')"
    return
}

$mods = (Pick 'MODS') -replace ',$', ''
Add-R -Layer $L -Id 'C01' -Name '模块清单' -Ok $true -Level 'INFO' -Detail $mods

$otherCron = (Pick 'OTHERCRON') -replace ',$', ''
if ($otherCron) {
    Add-R -Layer $L -Id 'C02' -Name '无其它模块抢占 cron.d' -Ok $false -Level 'WARN' `
        -Detail "同时提供 cron.d 的模块: $otherCron（若其 crond 也跑，会与本模块 crond 抢同一 cron 目录）"
}
else {
    Add-R -Layer $L -Id 'C02' -Name '无其它模块抢占 cron.d' -Ok $true -Detail '仅本模块提供 cron.d'
}

$ref = (Pick 'REF') -replace ',$', ''
if ($ref) {
    Add-R -Layer $L -Id 'C03' -Name '无其它模块引用本模块路径' -Ok $false -Level 'WARN' `
        -Detail "引用 $($Global:PX_Id) 的模块: $ref（跨模块耦合，procguard 曾误冻结本模块进程）"
}
else {
    Add-R -Layer $L -Id 'C03' -Name '无其它模块引用本模块路径' -Ok $true -Detail '无外部引用'
}

$ref2 = (Pick 'REF2') -replace ',$', ''
Add-R -Layer $L -Id 'C04' -Name '无其它模块引用运行时目录' -Ok ($ref2 -eq '') `
    -Level $(if ($ref2) { 'WARN' } else { 'PASS' }) `
    -Detail $(if ($ref2) { "引用本模块运行目录的模块: $ref2" } else { '运行目录仅本模块使用' })

$perm = (Pick 'PERM') -replace '~', ' / '
$permOk = $perm -match '^drwx' -and $perm -match 'root'
Add-R -Layer $L -Id 'C05' -Name '运行时目录属主与权限正常' -Ok $permOk -Detail $perm

$cronbin = (Pick 'CRONBIN') -replace ',$', ''
$bins = @($cronbin -split ',' | Where-Object { $_ } | Sort-Object -Unique)
Add-R -Layer $L -Id 'C06' -Name '系统中只有一份 crond 实现' -Ok ($bins.Count -le 1) `
    -Detail $(if ($bins.Count) { "crond 来源: " + ($bins -join ', ') } else { '未发现 crond 进程' })

$ipt = Pick 'IPT'
Add-R -Layer $L -Id 'C07' -Name '未在 nat 表插入本模块规则' -Ok ($ipt -eq '0') `
    -Detail "nat 表中含 printx 的规则数=$ipt"
