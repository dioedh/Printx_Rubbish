# =====================================================================
# Printx_Rubbish 检测套件 — 主入口
#
# 用法：
#   .\run.ps1                      # 全量七层
#   .\run.ps1 -Layer static        # 只跑代码静态层（日常复测）
#   .\run.ps1 -Layer base,static   # 跑指定几层
#   .\run.ps1 -NoDevice            # 不碰设备（只做静态与包检查）
#
# 判据真源：GitHub dioedh/magisk-module-baseline 默认分支 main
# 所有设备动作只读；脚本一律走 adb stdin 管道，不落地、不留残留。
# =====================================================================

[CmdletBinding()]
param(
    [string[]]$Layer = @('all'),
    [string]$Src,
    [string]$Zip,
    [string]$CheckPs1,
    [string]$Device = '',
    [switch]$NoDevice
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$proj = Split-Path $PSScriptRoot -Parent
$Global:PX_Proj = $proj
$Global:PX_Src  = if ($Src) { $Src } else { Join-Path $proj 'build' }
$Global:PX_Adb  = 'C:\Users\83845\platform-tools\adb.exe'
$Global:Adb     = $Global:PX_Adb
# 多设备在线时必须指定序列号，否则 adb 直接报 more than one device/emulator
$Global:Serial  = if ($Device) { $Device } else { $env:ANDROID_SERIAL }
$Global:PxConfDir = '/data/media/0/Android/PrintX/清理垃圾'

if (-not $Zip) {
    # 候选目录优先级：本模块 dist\ 产物目录 > 模块根 > 父目录（共享工作区，仅兜底）。
    # 父目录是多模块共享空间，会混进本模块历史散包与别的模块产物，绝不能和 dist 平级参与排序。
    $distDir = Join-Path $proj 'dist'
    $searchDirs = @()
    if (Test-Path -LiteralPath $distDir) { $searchDirs += $distDir }
    $searchDirs += $proj
    $searchDirs += (Split-Path $proj -Parent)
    $cand = @()
    foreach ($dir in $searchDirs) {
        if (-not $dir) { continue }
        $cand += @(Get-ChildItem -LiteralPath $dir -Filter 'Printx_Rubbish-v*.zip' -File -ErrorAction SilentlyContinue)
    }
    # 按版本号语义降序，避免旧散包被触碰后 LastWriteTime 反超新包；版本解析失败再退回时间戳。
    $cand = @($cand | Sort-Object `
        @{ Expression = { if ($_.Name -match 'v(\d+)\.(\d+)\.(\d+)') { [version]($Matches[1] + '.' + $Matches[2] + '.' + $Matches[3]) } else { [version]'0.0.0' } } }, `
        @{ Expression = { $_.LastWriteTime } } -Descending -Unique)
    if ($cand.Count) {
        $Zip = $cand[0].FullName
    }
}
$Global:PX_Zip = $Zip

if (-not $CheckPs1) {
    # 真源：dioedh/root-module-baseline 默认分支，本地 clone 每次 git pull 后即为最新
    $CheckPs1 = 'D:\工作流目录\模块开发基线\模块基线\tools\check.ps1'
}
$Global:PX_CheckPs1 = $CheckPs1

$Global:PX_Results = New-Object System.Collections.Generic.List[object]

# ---------- 本地版本 ----------
$propPath = Join-Path $Global:PX_Src 'module.prop'
$Global:PxLocalVer = ''
$Global:PX_Id = ''
if (Test-Path -LiteralPath $propPath) {
    $mt = [IO.File]::ReadAllText($propPath)
    if ($mt -match '(?m)^version=(.+)$') { $Global:PxLocalVer = $Matches[1].Trim() }
    if ($mt -match '(?m)^id=(.+)$')      { $Global:PX_Id = $Matches[1].Trim() }
}
if (-not $Global:PX_Id) { $Global:PX_Id = 'printx_rubbish' }

# ---------- 公共库 ----------
. (Join-Path $PSScriptRoot 'lib.ps1')

# ---------- 设备状态 ----------
$Global:HasDevice = $false
if (-not $NoDevice) { $Global:HasDevice = Test-Device }

Write-Host ''
Write-Host '══════════════════════════════════════════════════════════════' -ForegroundColor White
Write-Host '  Printx_Rubbish 检测套件 · 基线口径：dioedh/magisk-module-baseline@main' -ForegroundColor White
Write-Host '══════════════════════════════════════════════════════════════' -ForegroundColor White
Write-Host ("  源码: {0}" -f $Global:PX_Src) -ForegroundColor DarkGray
Write-Host ("  包:   {0}" -f $(if ($Global:PX_Zip) { $Global:PX_Zip } else { '未找到' })) -ForegroundColor DarkGray
Write-Host ("  版本: {0} | 设备: {1}" -f $Global:PxLocalVer, $(if ($Global:HasDevice) { '已连接' } else { '未连接（跳过设备层）' })) -ForegroundColor DarkGray

# ---------- 选层 ----------
$Layer = @($Layer | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$map = [ordered]@{
    base      = 'layer-1-base.ps1'
    static    = 'layer-2-static.ps1'
    sandbox   = 'layer-3-sandbox.ps1'
    runtime   = 'layer-4-runtime.ps1'
    conflict  = 'layer-5-conflict.ps1'
    lifecycle = 'layer-6-lifecycle.ps1'
    deadcode  = 'layer-7-deadcode.ps1'
}
$sel = if ($Layer -contains 'all') { @($map.Keys) } else { @($map.Keys | Where-Object { $_ -in $Layer }) }
if (-not $sel.Count) {
    Write-Host "  未知层：$($Layer -join ',')，可选：$($map.Keys -join ',')" -ForegroundColor Red
    exit 2
}

foreach ($k in $sel) {
    $file = Join-Path $PSScriptRoot $map[$k]
    if (-not (Test-Path -LiteralPath $file)) {
        Add-R -Layer $k -Id 'X00' -Name "层文件缺失 $($map[$k])" -Ok $false
        continue
    }
    try { . $file }
    catch {
        Add-R -Layer $k -Id 'X01' -Name "层执行异常" -Ok $false -Detail $_.Exception.Message
    }
}

# ---------- 汇总 ----------
$all = $Global:PX_Results
$pass = @($all | Where-Object Level -eq 'PASS').Count
$fail = @($all | Where-Object Level -eq 'FAIL')
$warn = @($all | Where-Object Level -eq 'WARN')
$skip = @($all | Where-Object Level -eq 'SKIP').Count
$info = @($all | Where-Object Level -eq 'INFO').Count

Write-Host ''
Write-Host '══════════════════════════════════════════════════════════════' -ForegroundColor White
Write-Host '  汇总' -ForegroundColor White
Write-Host '══════════════════════════════════════════════════════════════' -ForegroundColor White

# 分层统计
$layerName = @{ base = '基线合规'; static = '代码静态'; sandbox = '行为沙箱'; runtime = '设备运行态'; conflict = '模块冲突'; lifecycle = '装卸链'; deadcode = '死代码' }
Write-Host ''
Write-Host ('  {0,-10} {1,4} {2,6} {3,6} {4,6} {5,6}' -f '层', '项数', 'PASS', 'FAIL', 'WARN', 'SKIP') -ForegroundColor Gray
Write-Host ('  ' + ('-' * 48)) -ForegroundColor DarkGray
foreach ($k in $sel) {
    $g = @($all | Where-Object { $_.Layer -eq $k -or ($k -eq 'base' -and $_.Layer -eq '基线') -or ($k -eq 'static' -and $_.Layer -eq '静态') -or ($k -eq 'sandbox' -and $_.Layer -eq '沙箱') -or ($k -eq 'runtime' -and $_.Layer -eq '运行态') -or ($k -eq 'conflict' -and $_.Layer -eq '冲突') -or ($k -eq 'lifecycle' -and $_.Layer -eq '装卸') -or ($k -eq 'deadcode' -and $_.Layer -eq '死码') })
    if (-not $g.Count) { continue }
    $nm = $layerName[$k]
    Write-Host ('  {0,-10} {1,4} {2,6} {3,6} {4,6} {5,6}' -f `
        $nm, $g.Count,
        @($g | Where-Object Level -eq 'PASS').Count,
        @($g | Where-Object Level -eq 'FAIL').Count,
        @($g | Where-Object Level -eq 'WARN').Count,
        @($g | Where-Object Level -eq 'SKIP').Count)
}

Write-Host ''
Write-Host ("  合计 {0} 项：PASS {1} / FAIL {2} / WARN {3} / SKIP {4} / INFO {5}" -f $all.Count, $pass, $fail.Count, $warn.Count, $skip, $info)

if ($fail.Count) {
    Write-Host ''
    Write-Host '  阻断项：' -ForegroundColor Red
    foreach ($f in $fail) { Write-Host ("   ✗ [{0}] {1} — {2}" -f $f.Id, $f.Item, $f.Detail) -ForegroundColor Red }
}
if ($warn.Count) {
    Write-Host ''
    Write-Host '  提示项：' -ForegroundColor Yellow
    foreach ($w in $warn) { Write-Host ("   ! [{0}] {1} — {2}" -f $w.Id, $w.Item, $w.Detail) -ForegroundColor Yellow }
}

Write-Host ''
Write-Host '──────────────────────────────────────────────────────────────' -ForegroundColor DarkGray
if ($fail.Count -gt 0) {
    Write-Host ("  结论：有问题。$($fail.Count) 项阻断缺陷$(if($warn.Count){"，另有 $($warn.Count) 项提示"})。" ) -ForegroundColor Red
}
elseif ($warn.Count -gt 0) {
    Write-Host ("  结论：无阻断缺陷。$($warn.Count) 项提示项需判断是否处理。" ) -ForegroundColor Yellow
}
elseif ($skip -gt 0 -and $pass -eq 0) {
    Write-Host '  结论：未形成有效判定（大量项被跳过）。' -ForegroundColor Yellow
}
else {
    Write-Host ("  结论：无问题。$($all.Count) 项检查全部通过$(if($skip){"（$skip 项因环境跳过）"})。" ) -ForegroundColor Green
}
Write-Host '──────────────────────────────────────────────────────────────' -ForegroundColor DarkGray

if ($fail.Count -gt 0) { exit 1 } else { exit 0 }
