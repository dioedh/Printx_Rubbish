# =====================================================================
# Printx_Rubbish 检测套件 — 公共库
# 全部在电脑本地执行；对设备只做只读查询与 stdin 管道，不推脚本、不留残留。
# =====================================================================

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

# ---------- 结果收集 ----------
function Add-R {
    param(
        [Parameter(Mandatory)][string]$Layer,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Name,
        [bool]$Ok = $true,
        [string]$Detail = '',
        [ValidateSet('', 'PASS', 'FAIL', 'WARN', 'INFO', 'SKIP')][string]$Level = ''
    )
    if (-not $Level) { $Level = if ($Ok) { 'PASS' } else { 'FAIL' } }
    $Global:PX_Results.Add([pscustomobject]@{
        Layer  = $Layer
        Id     = $Id
        Item   = $Name
        Level  = $Level
        Detail = $Detail
    }) | Out-Null
    $color = switch ($Level) {
        'PASS' { 'DarkGray' }
        'FAIL' { 'Red' }
        'WARN' { 'Yellow' }
        'SKIP' { 'DarkYellow' }
        default { 'Cyan' }
    }
    Write-Host ("  [{0,-4}] {1,-4} {2}" -f $Level, $Id, $Name) -ForegroundColor $color
    if ($Detail) { Write-Host ("         └ " + $Detail) -ForegroundColor DarkGray }
}

function Add-Skip {
    param([string]$Layer, [string]$Id, [string]$Name, [string]$Reason)
    Add-R -Layer $Layer -Id $Id -Name $Name -Ok $true -Level 'SKIP' -Detail $Reason
}

# ---------- 设备通道 ----------
# 多设备同时在线时（真机 + 模拟器 + 无线调试），不带 -s 的 adb 会直接报
# "more than one device/emulator"，整个设备层全被判失败。这里统一走选定序列号。
function Adb-Sel {
    if ($Global:Serial) { return @('-s', $Global:Serial) }
    return @()
}

function Test-Device {
    if (-not $Global:Adb -or -not (Test-Path -LiteralPath $Global:Adb)) { return $false }
    $sel = Adb-Sel
    $out = & $Global:Adb @sel devices 2>$null
    return [bool]($out -match '(?m)^\S+\s+device\s*$')
}

# 单行命令：不要传含单引号的命令，复杂逻辑用 Invoke-AdbSh
function Invoke-Adb {
    param([Parameter(Mandatory)][string]$Cmd, [int]$TimeoutSec = 30)
    if ($Global:PX_Id) { $Cmd = $Cmd -replace 'Printx_Rubbish', $Global:PX_Id }
    $sel = Adb-Sel
    $job = & $Global:Adb @sel shell "su -c '$Cmd'" 2>&1
    return @{ Out = ($job -join "`n"); Rc = $LASTEXITCODE }
}

# 多行脚本：走 stdin，不落地文件
function Invoke-AdbSh {
    param([Parameter(Mandatory)][string]$Script, [int]$TimeoutSec = 90)
    $s = ($Script -replace "`r`n", "`n")
    if ($Global:PX_Id) { $s = $s -replace 'Printx_Rubbish', $Global:PX_Id }
    if (-not $s.EndsWith("`n")) { $s += "`n" }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($s)
    $sel = Adb-Sel
    $out = $bytes | & $Global:Adb @sel shell "su -c 'sh -s'" 2>&1
    return @{ Out = ($out -join "`n"); Rc = $LASTEXITCODE }
}

# 取一行命令的纯输出（去空行）
function Adb-OneLine {
    param([Parameter(Mandatory)][string]$Cmd)
    $r = Invoke-Adb -Cmd $Cmd
    return (($r.Out -split "`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
}

# ---------- 本地文件 ----------
function Read-Src {
    param([Parameter(Mandatory)][string]$RelPath)
    $p = Join-Path $Global:PX_Src $RelPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return [IO.File]::ReadAllText($p)
}

function Get-SrcBytes {
    param([Parameter(Mandatory)][string]$RelPath)
    $p = Join-Path $Global:PX_Src $RelPath
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return [IO.File]::ReadAllBytes($p)
}

# 返回 @{ HasBom; HasCrlf; FirstCrlfLine }
function Test-TextHygiene {
    param([Parameter(Mandatory)][string]$RelPath)
    $b = Get-SrcBytes -RelPath $RelPath
    if ($null -eq $b) { return $null }
    $hasBom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
    $txt = [Text.Encoding]::UTF8.GetString($b)
    $hasCrlf = $txt.Contains("`r`n")
    $firstLine = 0
    if ($hasCrlf) {
        $lines = $txt -split "`r`n"
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($i -lt $lines.Count - 1) { $firstLine = $i + 1; break }
        }
    }
    return @{ HasBom = $hasBom; HasCrlf = $hasCrlf; FirstCrlfLine = $firstLine }
}

# build 下全部文本类文件（相对路径）
function Get-TextFiles {
    $all = Get-ChildItem -LiteralPath $Global:PX_Src -Recurse -File
    return $all | Where-Object {
        $_.Extension -in '.sh', '.prop', '.txt', '.conf', '.html' -or
        $_.Name -in 'update-binary', 'updater-script', 'root'
    } | ForEach-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) }
}

# build 下全部 .sh（相对路径）
function Get-ShFiles {
    return Get-ChildItem -LiteralPath $Global:PX_Src -Recurse -File -Filter *.sh |
        ForEach-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) }
}

function Write-Head {
    param([string]$Text)
    Write-Host ''
    Write-Host ("── " + $Text + " " + ('─' * [Math]::Max(2, 62 - $Text.Length))) -ForegroundColor Cyan
}
