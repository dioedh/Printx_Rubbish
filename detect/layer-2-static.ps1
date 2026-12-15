# =====================================================================
# 层 2 — 代码静态层
# 不需要设备也能跑（仅 S01 语法检查借设备 sh -n，走 stdin 不落地）
# 判据全部针对 printx.sh / webroot / 安装器真实实现
# =====================================================================

$L = '静态'
Write-Head '层 2 · 代码静态'

$src  = Read-Src 'printx.sh'
if ($null -eq $src) {
    Add-R -Layer $L -Id 'S00' -Name 'printx.sh 存在' -Ok $false -Detail 'build/printx.sh 缺失'
    return
}
$srcNorm = ($src -replace "`r`n", "`n")

# 去注释后的正文（用于变量/命令审计，避免注释里出现的关键字误判）
$codeLines = @()
$ln = 0
foreach ($line in ($srcNorm -split "`n")) {
    $ln++
    $trim = $line.Trim()
    if ($trim.StartsWith('#')) { continue }
    $codeLines += [pscustomobject]@{ N = $ln; T = $line }
}
$code = ($codeLines | ForEach-Object { $_.T }) -join "`n"

# ---------- S01 全量语法检查（设备 sh -n，stdin 管道） ----------
if (-not $Global:HasDevice) {
    Add-Skip -Layer $L -Id 'S01' -Name '全部 .sh 语法检查' -Reason '设备未连接，sh -n 不可用（本机无 sh）'
}
else {
    $bad = @()
    $checked = 0
    foreach ($rel in Get-ShFiles) {
        $bytes = Get-SrcBytes -RelPath $rel
        if ($null -eq $bytes) { continue }
        $checked++
        # 多设备时必须带 -s：不带的话 adb 立刻退出，写管道的一端被关闭，会抛“管道正在被关闭”
        $sel = Adb-Sel
        $out = ($bytes | & $Global:Adb @sel shell "su -c 'sh -n'" 2>&1) -join ' '
        if ($LASTEXITCODE -ne 0) { $bad += "${rel}: $($out.Trim())" }
    }
    Add-R -Layer $L -Id 'S01' -Name '全部 .sh 语法检查（sh -n）' -Ok ($bad.Count -eq 0) `
        -Detail $(if ($bad.Count) { $bad -join ' ; ' } else { "$checked 个脚本语法全过" })
}

# ---------- S02 死函数 ----------
$defs = [regex]::Matches($srcNorm, '(?m)^([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{') |
    ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
$dead = @()
foreach ($d in $defs) {
    $c = ([regex]::Matches($srcNorm, "\b$([regex]::Escape($d))\b")).Count
    if ($c -le 1) { $dead += $d }
}
Add-R -Layer $L -Id 'S02' -Name '函数无死代码（定义外有调用点）' -Ok ($dead.Count -eq 0) `
    -Detail $(if ($dead.Count) { '无调用: ' + ($dead -join ', ') } else { "$($defs.Count) 个函数全部有调用点" })

# ---------- S03 配置键三处闭环 ----------
$defaultKeys = [regex]::Matches($srcNorm, '(?m)^(PrintX_[A-Za-z_]+)=\$\{\1:-') |
    ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique

# ensure_conf_keys 函数体
$ensureKeys = @()
$mEnsure = [regex]::Match($srcNorm, '(?ms)^ensure_conf_keys\s*\(\)\s*\{(.*?)\n\}')
if ($mEnsure.Success) {
    $ensureKeys = [regex]::Matches($mEnsure.Groups[1].Value, 'PrintX_[A-Za-z_]+') |
        ForEach-Object { $_.Value } | Sort-Object -Unique
}
$notEnsured = @($defaultKeys | Where-Object { $_ -notin $ensureKeys })
$notDefaulted = @($ensureKeys | Where-Object { $_ -notin $defaultKeys })
Add-R -Layer $L -Id 'S03' -Name '配置键闭环（默认值 ↔ 升级补齐表）' -Ok ($notEnsured.Count -eq 0 -and $notDefaulted.Count -eq 0) `
    -Detail $(
        $p = @()
        if ($notEnsured.Count)   { $p += '有默认值但不进补齐表: ' + ($notEnsured -join ', ') }
        if ($notDefaulted.Count) { $p += '补齐表里有但无默认值: ' + ($notDefaulted -join ', ') }
        if (-not $p.Count) { "默认值 $($defaultKeys.Count) 项，补齐表 $($ensureKeys.Count) 项，完全对齐" } else { $p -join ' | ' }
    )

# ---------- S04 未定义 / 拼错的配置变量 ----------
$usedKeys = [regex]::Matches($code, 'PrintX_[A-Za-z_]+') | ForEach-Object { $_.Value } | Sort-Object -Unique
# 提示文本里的占位符（如 "只认 PrintX_xxx=值"）不是真变量
$placeholders = @('PrintX_xxx')
$undef = @($usedKeys | Where-Object { $_ -notin $defaultKeys -and $_ -notin $placeholders })
Add-R -Layer $L -Id 'S04' -Name '无未定义 PrintX_ 变量' -Ok ($undef.Count -eq 0) `
    -Detail $(if ($undef.Count) { '引用但无默认值: ' + ($undef -join ', ') } else { "$($usedKeys.Count) 个键全部有默认值（占位符 $($placeholders -join ',') 已排除）" })

# ---------- S05 死配置键 ----------
$deadKeys = @()
foreach ($k in $defaultKeys) {
    $c = ([regex]::Matches($srcNorm, "\b$([regex]::Escape($k))\b")).Count
    if ($c -le 2) { $deadKeys += "$k($c)" }   # 默认赋值 + ensure 列表 = 2 次，等于 2 视为未真正使用
}
Add-R -Layer $L -Id 'S05' -Name '配置键被真正使用（非只声明）' -Ok ($deadKeys.Count -eq 0) `
    -Detail $(if ($deadKeys.Count) { '仅声明未使用: ' + ($deadKeys -join ', ') } else { '全部键都有实际读取点' })

# ---------- S06 子命令表完整性 ----------
# 源码里有三处 case "$CMD" in（主分发 305、菜单组 982、组内再分发 1056），
# 因此按「每个命令是否有 arm 分支 或 if [ "$CMD" = x ] 判定」而不是只解析第一个 case。
$allCmds = @('clean', 'dry', 'trim', 'mem', 'report', 'check', 'trash', 'restore', 'purge',
    'sdk', 'hollow', 'status', 'action', 'service', 'watch', 'guard')

# 「操作」按钮与页面实际调用的子命令（跳过 grep/ps 的匹配字符串行）
# 无页面模块由 action.sh 走 action 子命令，同样纳入覆盖检查
$webCmds = @()
foreach ($f in 'webroot/act.sh', 'webroot/state.sh', 'webroot/lastlog.sh', 'action.sh') {
    $t = Read-Src $f
    if ($null -eq $t) { continue }
    foreach ($line in ($t -replace "`r`n", "`n") -split "`n") {
        if ($line -match '\b(grep|ps -A|pgrep)\b') { continue }
        $m = [regex]::Match($line, 'sh\s+"?[^"\s]*printx\.sh"?\s+([a-z]+)')
        if ($m.Success) { $webCmds += $m.Groups[1].Value }
    }
}
$webCmds = @($webCmds | Sort-Object -Unique)

$noArm = @()
foreach ($c in $webCmds) {
    $armHit = $srcNorm -match "(?m)(^|[\s|(])$([regex]::Escape($c))(\s*\||\s*\))"
    $ifHit  = $srcNorm -match """\`$CMD""\s*=\s*""$([regex]::Escape($c))"""
    if (-not ($armHit -or $ifHit)) { $noArm += $c }
}
Add-R -Layer $L -Id 'S06' -Name '子命令表覆盖全部调用入口' -Ok ($noArm.Count -eq 0) `
    -Detail $(if ($noArm.Count) { '入口调用了无处理分支的命令: ' + ($noArm -join ', ') } else { "入口调用 $(($webCmds -join ',')) 全部有处理分支" })

# ---------- S07 未知子命令必须报错而不是落进清理 ----------
$unknownArm = $srcNorm -match '(?m)^\s*\*\)'
$modeEmptyGuard = $srcNorm -match 'MODE=""'
Add-R -Layer $L -Id 'S07' -Name '未知子命令不落进清理主流程' -Ok ($unknownArm -and $modeEmptyGuard) `
    -Detail $(if ($unknownArm -and $modeEmptyGuard) { '有 *) 分支且置 MODE=""，手滑打错命令不会静默跑清理' } else { "*) 分支=$unknownArm MODE空守卫=$modeEmptyGuard" })

# ---------- S08 rm -rf 逐处归属审计 ----------
$rmHits = [regex]::Matches($srcNorm, '(?m)^.*rm\s+-rf\s+(.+)$')
$risky = @()
$safePats = 'CLEAN_LOCK|SVC_LOCK|LOCK_DIR|TRASH|RUN_DIR|CONF_DIR|LOG_file|\.junk\.list|\.trash|"$p"|\$p\b'
foreach ($h in $rmHits) {
    $lineTxt = $h.Value.Trim()
    $arg = $h.Groups[1].Value.Trim()
    if ($arg -match $safePats) { continue }
    # 骨架 R08：运行期产物只许占 /data/adb/<id>/，所以 /data/adb/ 下除 modules 之外的
    # 明确路径都属于本模块私有（含升级时要清的旧固定名目录）。带通配的不算，仍报人工确认。
    if ($arg -notmatch '\*' -and $arg -match '/data/adb/(?!modules\b)') { continue }
    $risky += $lineTxt
}
Add-R -Layer $L -Id 'S08' -Name 'rm -rf 全部作用于私有/受保护路径' -Ok ($risky.Count -eq 0) `
    -Detail $(if ($risky.Count) { '需人工确认: ' + ($risky -join ' ; ') } else { "$($rmHits.Count) 处 rm -rf 均作用于锁/回收站/运行时目录或已过 delete_path 守卫的变量" })

# ---------- S09 安全红线：resource-cache / adb / system ----------
$forbiddenFn = [regex]::Match($srcNorm, '(?ms)^extra_forbidden\s*\(\)\s*\{(.*?)\n\}')
$hardFn      = [regex]::Match($srcNorm, '(?ms)^hard_denied\s*\(\)\s*\{(.*?)\n\}')
$rcGuard   = $forbiddenFn.Success -and ($forbiddenFn.Groups[1].Value -match '/data/resource-cache')
$adbGuard  = $hardFn.Success -and ($hardFn.Groups[1].Value -match '/data/adb')
$sysGuard  = $hardFn.Success -and ($hardFn.Groups[1].Value -match '/data/system')
$guardFirst = [regex]::Match($srcNorm, '(?ms)^delete_path\s*\(\)\s*\{(.{0,220})')
$callsGuard = $guardFirst.Success -and ($guardFirst.Groups[1].Value -match 'hard_denied')
Add-R -Layer $L -Id 'S09' -Name '安全红线：resource-cache / adb / system 硬保护' `
    -Ok ($rcGuard -and $adbGuard -and $sysGuard -and $callsGuard) `
    -Detail "resource-cache=$rcGuard adb=$adbGuard system=$sysGuard delete_path先过守卫=$callsGuard"

# ---------- S10 缓存判定不放宽到应用数据 ----------
$cacheFn = [regex]::Match($srcNorm, '(?ms)^is_cache_path\s*\(\)\s*\{(.*?)\n\}')
$cacheBody = if ($cacheFn.Success) { $cacheFn.Groups[1].Value } else { '' }
$looseGlob = $cacheBody -match '(?<![/\w])\*[Cc]ache\b' -or $cacheBody -match '\b[Cc]ache\*'
Add-R -Layer $L -Id 'S10' -Name '缓存判定只认目录名，不误伤应用数据' -Ok (-not $looseGlob) `
    -Detail $(if ($looseGlob) { '出现 *cache / cache* 尾部通配，会把 avatarcache 这类数据目录误判为缓存' } else { '只匹配 */cache、*/Cache、*/cache2 三种目录名' })

# ---------- S11 包内不得含检测/测试脚本 ----------
# 新骨架规定模块根必须有 verify.sh（功能验收），build 时排除 tools\，两者都不是"混入"
$forbid = Get-ChildItem -LiteralPath $Global:PX_Src -Recurse -File |
    Where-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) -notmatch '^tools[\\/]' } |
    Where-Object { $_.Name -ne 'verify.sh' } |
    Where-Object { $_.Name -match '(?i)(^|[._-])(check|test|stress|verify|debug|audit|detect)' }
Add-R -Layer $L -Id 'S11' -Name '包内无检测/测试脚本' -Ok ($forbid.Count -eq 0) `
    -Detail $(if ($forbid.Count) { '混入: ' + (($forbid | ForEach-Object { $_.Name }) -join ', ') } else { '运行必需文件之外无多余脚本' })

# ---------- S12 调试残留 ----------
$leftover = @()
foreach ($t in $codeLines) {
    if ($t.T -match '(?i)\b(TODO|FIXME|XXX|HACK|DEBUG)\b') { $leftover += "L$($t.N): $($t.T.Trim())" }
}
Add-R -Layer $L -Id 'S12' -Name '无 TODO/FIXME/DEBUG 残留' -Ok ($leftover.Count -eq 0) `
    -Detail $(if ($leftover.Count) { ($leftover | Select-Object -First 5) -join ' ; ' } else { '无调试标记' })

# ---------- S13 入口契约 ----------
# 有页面：state.sh 必须给齐 KV，act.sh 必须只有一个 @@LOG@@ 分隔符。
# 无页面：只能靠 action.sh 走纯函数子命令，不允许出现 am start（点操作被拽进浏览器）。
$hasWeb = Test-Path -LiteralPath (Join-Path $Global:PX_Src 'webroot')
if ($hasWeb) {
    $stateTxt = Read-Src 'webroot/state.sh'
    $actTxt   = Read-Src 'webroot/act.sh'
    $kvNeed = 'VER', 'CODE', 'DRY', 'CROND', 'WATCH', 'IDMAP', 'REPO', 'TRASHN', 'TRASHMB', 'LAST'
    $kvMiss = @()
    foreach ($k in $kvNeed) { if ($stateTxt -notmatch "\b$k=") { $kvMiss += $k } }
    $logMark = 0
    if ($actTxt) {
        # 只统计非注释行；act.sh 头部注释里也解释了 @@LOG@@ 的用途
        foreach ($line in ($actTxt -replace "`r`n", "`n") -split "`n") {
            if ($line.TrimStart().StartsWith('#')) { continue }
            $logMark += ([regex]::Matches($line, '@@LOG@@')).Count
        }
    }
    Add-R -Layer $L -Id 'S13' -Name '入口契约（KV 键 + @@LOG@@ 唯一）' `
        -Ok ($kvMiss.Count -eq 0 -and $logMark -eq 1) `
        -Detail "state.sh 缺键: $(if($kvMiss.Count){$kvMiss -join ','}else{'无'}) | act.sh @@LOG@@ 出现 $logMark 次"
}
else {
    $actTxt2 = Read-Src 'action.sh'
    $callAction = ($actTxt2 -match 'printx\.sh"?\s+action')
    $amHit = $false
    if ($actTxt2) {
        foreach ($line in ($actTxt2 -replace "`r`n", "`n") -split "`n") {
            if ($line.TrimStart().StartsWith('#')) { continue }
            if ($line -match '\bam\s+start\b') { $amHit = $true }
        }
    }
    Add-R -Layer $L -Id 'S13' -Name '入口契约（无页面，action.sh 走纯函数）' `
        -Ok ($callAction -and -not $amHit) `
        -Detail "无 webroot/；action.sh 调 action=$callAction，含 am start=$amHit"
}

# ---------- S14 日志上限与轮转 ----------
$rotDef = ([regex]::Matches($srcNorm, '(?m)^rotate_log\s*\(\)')).Count
$rotCall = ([regex]::Matches($srcNorm, 'rotate_log\s*$|rotate_log\s*;|rotate_log\b')).Count
Add-R -Layer $L -Id 'S14' -Name '日志有上限且会轮转' -Ok ($rotDef -ge 1 -and $rotCall -ge 2) `
    -Detail "定义 $rotDef 处，出现 $rotCall 次（含定义）；上限键 PrintX_LogMaxKB"

# ---------- S15 shebang 一致性 ----------
$badShebang = @()
foreach ($rel in Get-ShFiles) {
    $t = Read-Src $rel
    if ($null -eq $t) { continue }
    $first = ($t -split "`n")[0].Trim()
    if ($first -ne '#!/system/bin/sh') { $badShebang += "$rel → $first" }
}
Add-R -Layer $L -Id 'S15' -Name 'shebang 统一为 /system/bin/sh' -Ok ($badShebang.Count -eq 0) `
    -Detail $(if ($badShebang.Count) { $badShebang -join ' ; ' } else { "$((Get-ShFiles).Count) 个脚本 shebang 一致" })

# ---------- S16 版本号不外露在说明里 ----------
$readme = Read-Src '..\README.md'
if ($null -eq $readme) {
    $readme = ''
    $rp = Join-Path (Split-Path $Global:PX_Src -Parent) 'README.md'
    if (Test-Path -LiteralPath $rp) { $readme = [IO.File]::ReadAllText($rp) }
}
$verInReadme = [regex]::Matches($readme, '\bv?\d+\.\d+\.\d+\b') | ForEach-Object { $_.Value } | Sort-Object -Unique
Add-R -Layer $L -Id 'S16' -Name 'README 不写版本号' -Ok ($verInReadme.Count -eq 0) `
    -Detail $(if ($verInReadme.Count) { '出现版本号: ' + ($verInReadme -join ', ') } else { 'README 只写功能，无版本号' })
