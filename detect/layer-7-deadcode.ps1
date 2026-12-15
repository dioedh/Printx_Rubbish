# =====================================================================
# 层 7 — 死代码 / 冗余
# 只读：不改源码、不连设备，全部是 shell 文本分析。
# 判据：函数定义但无调用、重复定义、隐式递归、顶层变量无人读、
#       配置键只写不读 / 读而无默认值、case 不可达分支、
#       已删功能残留字样、空函数、未知脚本入口、shell 反模式。
# =====================================================================

$L = '死码'
Write-Head '层 7 · 死代码 / 冗余'

$shFiles = Get-ChildItem -LiteralPath $Global:PX_Src -Recurse -File -Filter *.sh | Sort-Object Name
$texts = @{}
foreach ($f in $shFiles) { $texts[$f.Name] = [IO.File]::ReadAllText($f.FullName) }
$all = ($texts.Values) -join "`n"
$allLines = $all -split "`n"

# ---------- T01 函数定义 vs 调用 ----------
$defs = @{}
foreach ($f in $shFiles) {
    $ln = 0
    foreach ($line in ($texts[$f.Name] -split "`n")) {
        $ln++
        if ($line -match '^\s*#') { continue }
        if ($line -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{') {
            $n = $Matches[1]
            if (-not $defs.ContainsKey($n)) { $defs[$n] = @() }
            $defs[$n] += [pscustomobject]@{ File = $f.Name; Line = $ln }
        }
    }
}
$deadFn = @()
$dupFn = @()
foreach ($n in $defs.Keys) {
    if ($defs[$n].Count -gt 1) { $dupFn += "$n($($defs[$n].Count)次)" }
    $callN = 0
    foreach ($line in $allLines) {
        if ($line -match '^\s*#') { continue }
        if ($line -match "^\s*$([regex]::Escape($n))\s*\(\)\s*\{") { continue }
        $callN += ([regex]::Matches($line, "(?<![A-Za-z0-9_`$])$([regex]::Escape($n))(?![A-Za-z0-9_])")).Count
    }
    if ($callN -eq 0) { $deadFn += "$n(L$($defs[$n][0].Line))" }
}
Add-R -Layer $L -Id 'T01' -Name '函数定义都有调用点' -Ok ($deadFn.Count -eq 0) `
    -Detail ("函数 $($defs.Count) 个；死函数=" + $(if ($deadFn.Count) { $deadFn -join ', ' } else { '0' }))
Add-R -Layer $L -Id 'T02' -Name '函数无重复定义' -Ok ($dupFn.Count -eq 0) `
    -Detail ("重复=" + $(if ($dupFn.Count) { $dupFn -join ', ' } else { '0' }))

# ---------- T03 顶层赋值变量无人读 ----------
$assign = @()
$ln = 0
foreach ($line in ($texts['printx.sh'] -split "`n")) {
    $ln++
    if ($line -match '^\s*#') { continue }
    if ($line -match '^([A-Za-z_][A-Za-z0-9_]*)=') { $assign += [pscustomobject]@{ Name = $Matches[1]; Line = $ln } }
}
$orphanVars = @()
foreach ($a in $assign) {
    $use = ([regex]::Matches($all, "(?<![A-Za-z0-9_`$])\`$(\{|)$([regex]::Escape($a.Name))(?![A-Za-z0-9_])")).Count
    $use += ([regex]::Matches($all, "\`$\{$([regex]::Escape($a.Name))[\[\}:]")).Count
    if ($use -eq 0) { $orphanVars += "$($a.Name)(L$($a.Line))" }
}
Add-R -Layer $L -Id 'T03' -Name '顶层赋值变量都有读取点' -Ok ($orphanVars.Count -eq 0) `
    -Detail ("顶层赋值 $($assign.Count) 个；无人读=" + $(if ($orphanVars.Count) { $orphanVars -join ', ' } else { '0' }))

# ---------- T04/T05 配置键双向 ----------
$confKeys = [regex]::Matches($all, '(?m)^(PrintX_[A-Za-z_]+)=') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
$readKeys = [regex]::Matches($all, '\$\{?(PrintX_[A-Za-z_]+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
$readOnly = @($confKeys | Where-Object { $readKeys -notcontains $_ })
$readNoDefault = @($readKeys | Where-Object { $confKeys -notcontains $_ } | Where-Object { $_ -ne 'PrintX_xxx' })
Add-R -Layer $L -Id 'T04' -Name '配置键都有读取点' -Ok ($readOnly.Count -eq 0) `
    -Detail ("默认值键 $($confKeys.Count) 个；只写不读=" + $(if ($readOnly.Count) { $readOnly -join ', ' } else { '0' }))
Add-R -Layer $L -Id 'T05' -Name '被读取的键都有默认值' -Ok ($readNoDefault.Count -eq 0) `
    -Detail ("读取 $($readKeys.Count) 个；无默认值=" + $(if ($readNoDefault.Count) { $readNoDefault -join ', ' } else { '0' }))

# ---------- T06 case 重复标签（按 case 块分组） ----------
$dupCase = @()
foreach ($f in $shFiles) {
    $depth = 0
    $blocks = @{}
    foreach ($line in ($texts[$f.Name] -split "`n")) {
        if ($line -match '^\s*#') { continue }
        if ($line -match '\bcase\b.*\bin\s*$') { $depth++; $blocks[$depth] = @(); continue }
        if ($line -match '^\s*esac\b') { $blocks.Remove($depth); if ($depth -gt 0) { $depth-- }; continue }
        if ($depth -ge 1 -and $line -match '^\s*([A-Za-z0-9_\|\*\-]+)\)') {
            foreach ($p in ($Matches[1] -split '\|')) { if ($p.Trim()) { $blocks[$depth] += $p.Trim() } }
        }
    }
    foreach ($k in $blocks.Keys) {
        $dups = @($blocks[$k] | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { "$($_.Name)×$($_.Count)" })
        if ($dups.Count) { $dupCase += "$($f.Name) 第$k 个 case: " + ($dups -join ', ') }
    }
}
Add-R -Layer $L -Id 'T06' -Name 'case 无重复标签（无不可达分支）' -Ok ($dupCase.Count -eq 0) `
    -Detail $(if ($dupCase.Count) { $dupCase -join ' | ' } else { '0' })

# ---------- T07 函数体内自调用（隐式递归） ----------
$selfCall = @()
$knownRec = @{ 'extra_rm' = '按白名单前缀下钻目录，深度由文件系统层次限定' }
foreach ($n in $defs.Keys) {
    $d = $defs[$n][0]
    $lines = $texts[$d.File] -split "`n"
    $ind = ([regex]::Match($lines[$d.Line-1], '^(\s*)')).Groups[1].Value
    $body = @()
    if ($lines[$d.Line-1] -match '\{.*\}\s*$') { $body = @() }
    else {
        for ($i = $d.Line; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match "^$([regex]::Escape($ind))\}$") { break }
            $body += $lines[$i]
        }
    }
    $hits = 0
    foreach ($b in $body) {
        if ($b -match '^\s*#') { continue }
        $hits += ([regex]::Matches($b, "(?<![A-Za-z0-9_`$])$([regex]::Escape($n))(?![A-Za-z0-9_])")).Count
    }
    if ($hits -gt 0 -and -not $knownRec.ContainsKey($n)) { $selfCall += "$n($hits 处自调用)" }
}
Add-R -Layer $L -Id 'T07' -Name '函数体内无自调用（无隐式递归）' -Ok ($selfCall.Count -eq 0) `
    -Detail $(if ($selfCall.Count) { $selfCall -join ', ' } else { '0' })

# ---------- T08 已删功能残留字样 ----------
$banWords = @('RepoKey', 'RepoURL', 'repo_key', 'getevent', 'read_key', 'state\.sh', 'lastlog', 'index\.html', 'am start', 'listener')
$migWords = @(
    @{ Word = 'volkey'; Allow = @('printx.sh', 'uninstall.sh') },
    @{ Word = 'webroot'; Allow = @('customize.sh') },
    @{ Word = 'menu'; Allow = @('printx.sh') }
)
$staleHit = @()
foreach ($f in $shFiles) {
    $ln = 0
    foreach ($line in ($texts[$f.Name] -split "`n")) {
        $ln++
        foreach ($w in $banWords) { if ($line -match $w) { $staleHit += "$($f.Name):$ln [禁用词 $w] $($line.Trim())" } }
        foreach ($m in $migWords) {
            if ($line -match $m.Word -and ($m.Allow -notcontains $f.Name)) { $staleHit += "$($f.Name):$ln [$($m.Word) 不在允许文件] $($line.Trim())" }
        }
    }
}
Add-R -Layer $L -Id 'T08' -Name '无已删功能的残留字样' -Ok ($staleHit.Count -eq 0) `
    -Detail $(if ($staleHit.Count) { $staleHit -join ' ;; ' } else { '0' })

# ---------- T09 空函数体 ----------
$emptyFn = @()
foreach ($f in $shFiles) {
    $lines = $texts[$f.Name] -split "`n"
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{\s*\}') { $emptyFn += "$($f.Name):$($i+1) $($Matches[1])" }
    }
}
Add-R -Layer $L -Id 'T09' -Name '无空函数体' -Ok ($emptyFn.Count -eq 0) `
    -Detail $(if ($emptyFn.Count) { $emptyFn -join ', ' } else { '0' })

# ---------- T10 脚本都是已知入口 ----------
$known = @('printx.sh', 'service.sh', 'action.sh', 'verify.sh', 'customize.sh', 'uninstall.sh')
$unknown = @($shFiles.Name | Where-Object { $known -notcontains $_ })
Add-R -Layer $L -Id 'T10' -Name '脚本文件都是已知入口' -Ok ($unknown.Count -eq 0) `
    -Detail ("脚本 $($shFiles.Count) 个；未知=" + $(if ($unknown.Count) { $unknown -join ', ' } else { '0' }))

# ---------- T11 shell 反模式 ----------
$anti = @()
$rules = @(
    @{ Re = '\becho\s+-e\b'; Why = 'echo -e 在部分 sh 上不解析转义' },
    @{ Re = '\bfor\s+\w+\s+in\s+\$\(ls\b'; Why = 'for in $(ls) 会被空格/换行拆断' },
    @{ Re = '`[^`]+`'; Why = '反引号命令替换可读性差、易嵌套错' },
    @{ Re = '\[\s+\$[A-Za-z_][A-Za-z0-9_]*\s+[=!]=?\s'; Why = 'test 里变量未加引号，空值会报错' }
)
foreach ($r in $rules) {
    foreach ($f in $shFiles) {
        $ln = 0
        foreach ($line in ($texts[$f.Name] -split "`n")) {
            $ln++
            if ($line -match '^\s*#') { continue }
            if ($line -match $r.Re) { $anti += "$($f.Name):$ln $($r.Why)" }
        }
    }
}
Add-R -Layer $L -Id 'T11' -Name '无 shell 反模式写法' -Ok ($anti.Count -eq 0) `
    -Detail $(if ($anti.Count) { ($anti | Select-Object -First 12) -join ' ;; ' } else { '0' })
