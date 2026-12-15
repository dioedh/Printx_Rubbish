# =====================================================================
# 层 1 — 基线合规层
# 判据真源：GitHub dioedh/magisk-module-baseline 默认分支 main 的 tools/check.ps1
# 本层 = 官方 check.ps1 结论 + 官方未覆盖的扩展项（权限、安装器下限、$INFO、卫生）
# =====================================================================

$L = '基线'

Write-Head '层 1 · 基线合规'

# ---------- module.prop ----------
$mpTxt = Read-Src 'module.prop'
if ($null -eq $mpTxt) {
    Add-R -Layer $L -Id 'B01' -Name 'module.prop 存在且六字段齐全' -Ok $false -Detail 'build/module.prop 缺失'
}
else {
    $props = [ordered]@{}
    foreach ($line in ($mpTxt -replace "`r`n", "`n") -split "`n") {
        $t = $line.Trim()
        if (-not $t -or $t.StartsWith('#')) { continue }
        $i = $t.IndexOf('=')
        if ($i -gt 0) { $props[$t.Substring(0, $i).Trim()] = $t.Substring($i + 1) }
    }
    $need = 'id', 'name', 'version', 'versionCode', 'author', 'description'
    $miss = @($need | Where-Object { -not $props.Contains($_) -or [string]::IsNullOrWhiteSpace($props[$_]) })
    Add-R -Layer $L -Id 'B01' -Name 'module.prop 六字段齐全' -Ok ($miss.Count -eq 0) `
        -Detail $(if ($miss.Count) { '缺: ' + ($miss -join ', ') } else { ($need | ForEach-Object { "$_=$($props[$_])" }) -join ' | ' })

    # B02 id 命名：新版骨架用 -cmatch（大小写敏感），首字母大写直接 FAIL
    $id = [string]$props['id']
    $idStrict = $id -cmatch '^[a-z][a-z0-9._-]*$'
    Add-R -Layer $L -Id 'B02' -Name 'id 命名合规（骨架 -cmatch 口径）' -Ok $idStrict `
        -Detail $(if ($idStrict) { "id=$id" } else { "id=$id 首字母大写；新版骨架 check.ps1 用 -cmatch 判 FAIL，会拦住打包。改小写后设备上会出现两个模块目录，须配合安装时清理旧 id" })

    # B03 version 格式：可选 v 前缀，每段只能一位数字
    $ver = [string]$props['version']
    $verCore = $ver -replace '^v', ''
    $segOneDigit = $verCore -match '^\d(\.\d)*$'
    Add-R -Layer $L -Id 'B03' -Name 'version 格式（每段一位数字）' -Ok $segOneDigit `
        -Detail "version=$ver$(if(-not $segOneDigit){' ← 违反「每段只用一位数字，超 9 进位」'})"

    # B04 versionCode
    $vc = [string]$props['versionCode']
    $vcOk = $vc -match '^\d+$'
    Add-R -Layer $L -Id 'B04' -Name 'versionCode 为整数' -Ok $vcOk -Detail "versionCode=$vc"
}

# ---------- B05 安装器模式 ----------
$hasUB   = Test-Path -LiteralPath (Join-Path $Global:PX_Src 'META-INF/com/google/android/update-binary')
$hasScript = Test-Path -LiteralPath (Join-Path $Global:PX_Src 'META-INF/com/google/android/updater-script')
$hasCustomize = Test-Path -LiteralPath (Join-Path $Global:PX_Src 'customize.sh')
$hasFunc  = Test-Path -LiteralPath (Join-Path $Global:PX_Src 'common/functions.sh')
if ($hasUB -and $hasScript -and $hasCustomize) {
    $mode = if ($hasFunc) { 'MMT-Extended' } else { '极简安装器（无 common/functions.sh）' }
}
elseif ($hasCustomize) { $mode = 'Magisk 原生（customize.sh 钩子）' }
else { $mode = 'Magisk 原生（无 customize.sh）' }
Add-R -Layer $L -Id 'B05' -Name '安装器模式可识别' -Ok ($hasUB -and $hasScript) -Detail $mode

# ---------- B06 安装器 Magisk 版本下限 ----------
$ubTxt = Read-Src 'META-INF/com/google/android/update-binary'
if ($null -eq $ubTxt) {
    Add-R -Layer $L -Id 'B06' -Name 'update-binary 含 Magisk 版本下限检查' -Ok $false -Detail 'update-binary 缺失'
}
else {
    $hasVerCheck = $ubTxt -match 'MAGISK_VER_CODE'
    Add-R -Layer $L -Id 'B06' -Name 'update-binary 含 Magisk 版本下限检查' -Ok $true `
        -Level $(if ($hasVerCheck) { 'PASS' } else { 'WARN' }) `
        -Detail $(if ($hasVerCheck) { '含 MAGISK_VER_CODE 判定' } else { '缺 MAGISK_VER_CODE -lt 20400 下限；在过旧 Magisk 上安装会给出晦涩错误而非明确提示（低危）' })
}

# ---------- B07 换行与 BOM 卫生 ----------
$dirty = @()
foreach ($rel in Get-TextFiles) {
    $h = Test-TextHygiene -RelPath $rel
    if ($null -eq $h) { continue }
    if ($h.HasBom)  { $dirty += "$rel(BOM)" }
    if ($h.HasCrlf) { $dirty += "$rel(CRLF)" }
}
Add-R -Layer $L -Id 'B07' -Name '无 BOM / 无 CRLF' -Ok ($dirty.Count -eq 0) `
    -Detail $(if ($dirty.Count) { '命中: ' + ($dirty -join ', ') + ' ← 设备端 sh 会报 $''\r'': not found' } else { "扫描 $((Get-TextFiles).Count) 个文本文件全部干净" })

# ---------- B08 customize.sh 权限兜底覆盖全部 .sh ----------
$customTxt = Read-Src 'customize.sh'
if ($null -eq $customTxt) {
    Add-Skip -Layer $L -Id 'B08' -Name 'customize.sh set_perm 覆盖全部 .sh' -Reason '无 customize.sh'
}
else {
    $shs = Get-ShFiles
    $missPerm = @()
    foreach ($s in $shs) {
        $leaf = Split-Path $s -Leaf
        # set_perm 显式行 或 set_perm_recursive 覆盖其目录
        $hit = ($customTxt -match [regex]::Escape($leaf))
        if (-not $hit) { $missPerm += $s }
    }
    Add-R -Layer $L -Id 'B08' -Name 'customize.sh 权限兜底覆盖全部 .sh' -Ok ($missPerm.Count -eq 0) `
        -Detail $(if ($missPerm.Count) { '未覆盖: ' + ($missPerm -join ', ') } else { "$($shs.Count) 个 .sh 均有 set_perm（注意：这是兜底，包内本身应带 0755）" })
}

# ---------- B09 uninstall.sh 保留基线的 $INFO 回滚块 ----------
$unTxt = Read-Src 'uninstall.sh'
if ($null -eq $unTxt) {
    Add-R -Layer $L -Id 'B09' -Name 'uninstall.sh 处理 $INFO 回滚' -Ok $false -Detail 'uninstall.sh 缺失'
}
else {
    $hasInfo = $unTxt -match '\$INFO'
    Add-R -Layer $L -Id 'B09' -Name 'uninstall.sh 处理 $INFO 回滚' -Ok $true `
        -Level $(if ($hasInfo) { 'PASS' } else { 'INFO' }) `
        -Detail $(if ($hasInfo) { '含 $INFO 回滚' } else { '未用 $INFO；当前模块不覆盖 system/（$INFO 为空），属潜在坑而非现缺陷，不阻断' })
}

# ---------- B10 官方基线 check.ps1 ----------
$checkPs1 = $Global:PX_CheckPs1
if (-not $checkPs1 -or -not (Test-Path -LiteralPath $checkPs1)) {
    Add-Skip -Layer $L -Id 'B10' -Name '官方基线 check.ps1 判定' -Reason "未找到 $checkPs1（仓库 private，需 token 拉取）"
}
else {
    $raw = & $checkPs1 -Root $Global:PX_Src 2>&1 | Out-String
    $fail = 0; $warn = 0
    if ($raw -match '(\d+)\s*项失败') { $fail = [int]$Matches[1] }
    if ($raw -match '(\d+)\s*项警告') { $warn = [int]$Matches[1] }
    $tail = (($raw -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 3) -join ' / '
    $level = if ($fail -gt 0) { 'FAIL' } elseif ($warn -gt 0) { 'WARN' } else { 'PASS' }
    Add-R -Layer $L -Id 'B10' -Name '官方基线 check.ps1 判定' -Ok ($fail -eq 0) -Level $level `
        -Detail "失败=$fail 警告=$warn | $tail"
}

# ---------- B11 verify.sh 功能验收脚本（骨架第 15 段，硬 FAIL） ----------
$vfPath = Join-Path $Global:PX_Src 'verify.sh'
$vfText = if (Test-Path -LiteralPath $vfPath) { [IO.File]::ReadAllText($vfPath) } else { '' }
if (-not $vfText) {
    Add-R -Layer $L -Id 'B11' -Name 'verify.sh 功能验收脚本' -Ok $false `
        -Detail '缺失：新版骨架规定每个 zip 型模块必须有，且 build.ps1 检查不过直接中止打包'
}
else {
    $vItems = @(($vfText -replace "`r`n", "`n") -split "`n" | Where-Object { $_ -match '^\s*[^#\s][^|]*\|(OK|FAIL)\|' })
    $isTemplate = $vfText -match '骨架自带的保底自检'
    Add-R -Layer $L -Id 'B11' -Name 'verify.sh 功能验收脚本' -Ok ($vItems.Count -gt 0) `
        -Detail $(
            if ($vItems.Count -eq 0) { '没有任何「名称|OK|说明」格式行，等于空壳' }
            elseif ($isTemplate) { "有 $($vItems.Count) 条但仍是骨架模板，发布前必须换成自己的检查" }
            else { "$($vItems.Count) 条验收项" }
        )
}

# ---------- B12 features.md 功能清单对账（骨架第 16 段） ----------
$featPath = Join-Path $Global:PX_Src 'features.md'
if (-not (Test-Path -LiteralPath $featPath)) {
    Add-R -Layer $L -Id 'B12' -Name 'features.md 功能清单' -Ok $false -Level 'WARN' `
        -Detail '缺失：无从核对新功能有没有对应验收项'
}
else {
    $ftxt = [IO.File]::ReadAllText($featPath)
    $need = @()
    foreach ($ln in ($ftxt -replace "`r`n", "`n") -split "`n") {
        if ($ln -match '^\|\s*([^|]+?)\s*\|\s*verify\s*\|') { $need += $Matches[1].Trim() }
    }
    $miss = @($need | Where-Object { $vfText -notmatch [regex]::Escape($_ + '|OK|') -and $vfText -notmatch [regex]::Escape($_ + '|FAIL|') })
    Add-R -Layer $L -Id 'B12' -Name 'features.md 功能清单对账' -Ok ($need.Count -gt 0 -and $miss.Count -eq 0) `
        -Detail $(
            if ($need.Count -eq 0) { '清单里没有标 verify 的功能行' }
            elseif ($miss.Count) { '这些功能在 verify.sh 里没有对应项: ' + ($miss -join '、') }
            else { "标 verify 的 $($need.Count) 项都有对应验收项" }
        )
}

# ---------- B13 生命周期动态打点（骨架第 14 段，WARN） ----------
$stageMap = @(
    @('post-fs-data.sh', 'pfd'),
    @('service.sh', 'svc'),
    @('boot-completed.sh', 'boot')
)
$noMark = @()
foreach ($sm in $stageMap) {
    $p = Join-Path $Global:PX_Src $sm[0]
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $t = [IO.File]::ReadAllText($p)
    if ($t -notmatch ('\b' + [regex]::Escape($sm[1]) + '\.start\b')) { $noMark += $sm[0] }
}
Add-R -Layer $L -Id 'B13' -Name '生命周期动态打点完整' -Ok ($noMark.Count -eq 0) -Level $(if ($noMark.Count) { 'WARN' } else { 'PASS' }) `
    -Detail $(if ($noMark.Count) { '缺 run/<stage>.start 打点，verify.ps1 测不出执行段: ' + ($noMark -join ', ') } else { '打点齐全，可用 verify.ps1 做运行时检测' })
