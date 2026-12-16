# =====================================================================
# 层 6 — 装 / 卸链层
# 包权限位、包与源一致性、设备端实际权限、卸载覆盖范围
# =====================================================================

$L = '装卸'
Write-Head '层 6 · 装 / 卸链'

# ---------- L01 / L02 zip 包 ----------
$zipPath = $Global:PX_Zip
if (-not $zipPath -or -not (Test-Path -LiteralPath $zipPath)) {
    Add-Skip -Layer $L -Id 'L01' -Name 'zip 包结构与权限位' -Reason "未指定或未找到包：$zipPath"
}
else {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
    $za = $null
    try { $za = [System.IO.Compression.ZipFile]::OpenRead($zipPath) } catch { }
    if ($null -eq $za) {
        Add-R -Layer $L -Id 'L01' -Name 'zip 包结构可读' -Ok $false -Detail "无法打开包：$zipPath"
    }
    else {
        $entries = @()
        foreach ($e in $za.Entries) {
            $unix = ([int]$e.ExternalAttributes -shr 16) -band 0x1FF
            $entries += [pscustomobject]@{
                Name = $e.FullName
                Size = $e.Length
                Mode = if ($unix -ne 0) { [Convert]::ToString($unix, 8) } else { '644' }
            }
        }
        $za.Dispose()

        # 与源对比（文件集合）。按骨架打包规则：tools\ / run\ / dist\ 与 *.md 不进包，
        # build-info.txt 是构建产物，只允许包内有；.upload-baseline/.git*/.tmp 为开发侧文件，同样不进包。
        $srcFiles = Get-ChildItem -LiteralPath $Global:PX_Src -Recurse -File |
            Where-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) -notmatch '^(tools|run|dist)[\\/]' } |
            Where-Object { $_.Extension -ne '.md' } |
            Where-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) -replace '\\', '/' -ne '.upload-baseline' } |
            Where-Object { $_.Extension -ne '.tmp' -and $_.Name -notlike '.git*' } |
            ForEach-Object { $_.FullName.Substring($Global:PX_Src.Length + 1) -replace '\\', '/' }
        $zipFiles = @($entries | Where-Object { $_.Name -notlike '*/' } | ForEach-Object { $_.Name })
        $zipFiles = @($zipFiles | Where-Object { $_ -ne 'build-info.txt' })
        $missInZip = @($srcFiles | Where-Object { $_ -notin $zipFiles })
        $extraInZip = @($zipFiles | Where-Object { $_ -notin $srcFiles })
        Add-R -Layer $L -Id 'L01' -Name '包内文件与源码一致（无多无少）' `
            -Ok ($missInZip.Count -eq 0 -and $extraInZip.Count -eq 0) `
            -Detail $(
                $msg = @("包内 $($zipFiles.Count) 个文件，源 $($srcFiles.Count) 个")
                if ($missInZip.Count) { $msg += '包内缺: ' + ($missInZip -join ', ') }
                if ($extraInZip.Count) { $msg += '包内多: ' + ($extraInZip -join ', ') }
                $msg -join ' | '
            )

        # 权限位：*.sh 与安装器须 0755
        $badMode = @()
        foreach ($e in $entries) {
            $need = ($e.Name -match '\.sh$') -or ($e.Name -match 'META-INF/.+/(update-binary|updater-script)$')
            if (-not $need) { continue }
            $m = [Convert]::ToInt32($e.Mode, 8)
            if (($m -band 0x49) -ne 0x49) { $badMode += "$($e.Name)=$($e.Mode)" }   # 0o111 执行位
        }
        Add-R -Layer $L -Id 'L02' -Name '包内脚本带 0755 执行位' -Ok ($badMode.Count -eq 0) `
            -Detail $(if ($badMode.Count) { '缺执行位: ' + ($badMode -join ', ') + ' ← 靠 customize.sh set_perm 兜底，属包构建缺陷' } else { '全部 .sh 与安装器均为 0755' })

        # ---------- L07 build-info.txt（发布规范：包内必须有，id/version 与 module.prop 一致） ----------
        $propTxt = [IO.File]::ReadAllText((Join-Path $Global:PX_Src 'module.prop'))
        $propId  = if ($propTxt -match '(?m)^id=(.+)$') { $Matches[1].Trim() } else { '' }
        $propVer = if ($propTxt -match '(?m)^version=(.+)$') { $Matches[1].Trim() } else { '' }
        if (-not ($entries | Where-Object { $_.Name -eq 'build-info.txt' })) {
            Add-R -Layer $L -Id 'L07' -Name '包内 build-info.txt' -Ok $false `
                -Detail '缺失：发布规范要求包内带构建信息（id/version/built/commit），否则排错时看不出这包是哪次打的'
        }
        else {
            $za2 = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $e2 = $za2.GetEntry('build-info.txt')
                $sr = New-Object IO.StreamReader($e2.Open())
                $bi = $sr.ReadToEnd(); $sr.Dispose()
            }
            finally { $za2.Dispose() }
            $biId  = if ($bi -match '(?m)^id=(.+)$') { $Matches[1].Trim() } else { '' }
            $biVer = if ($bi -match '(?m)^version=(.+)$') { $Matches[1].Trim() } else { '' }
            Add-R -Layer $L -Id 'L07' -Name '包内 build-info.txt 与 module.prop 一致' -Ok ($biId -eq $propId -and $biVer -eq $propVer) `
                -Detail "build-info: id=$biId version=$biVer；module.prop: id=$propId version=$propVer"
        }

        # ---------- L08 包落 dist 并带 sha256（发布规范第 52 行） ----------
        $zipDir = Split-Path $zipPath -Parent
        $inDist = (Split-Path $zipDir -Leaf) -eq 'dist'
        $shaFile = "$zipPath.sha256"
        $shaOk = $false
        if (Test-Path -LiteralPath $shaFile) {
            $want = ((Get-Content -LiteralPath $shaFile -Raw) -split '\s+')[0].Trim().ToLower()
            $got  = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
            $shaOk = ($want -eq $got)
        }
        Add-R -Layer $L -Id 'L08' -Name '包落 dist\ 且 sha256 校验一致' -Ok ($inDist -and $shaOk) `
            -Detail "在 dist 目录=$inDist；同目录 sha256 文件=$([bool](Test-Path -LiteralPath $shaFile))，哈希一致=$shaOk"
    }
}

# ---------- L03 设备端实际权限 ----------
if (-not $Global:HasDevice) {
    Add-Skip -Layer $L -Id 'L03' -Name '设备端脚本权限' -Reason '设备未连接'
}
else {
    $permScript = @'
MOD=/data/adb/modules/Printx_Rubbish
for f in printx.sh service.sh uninstall.sh verify.sh customize.sh; do
  [ -f "$MOD/$f" ] && echo "@@P@@$f $(stat -c '%a' "$MOD/$f" 2>/dev/null)"
done
echo "@@MU@@$([ -d /data/adb/modules_update/Printx_Rubbish ] && stat -c '%a' /data/adb/modules_update/Printx_Rubbish/printx.sh 2>/dev/null)"
echo "@@HASH@@$(sha256sum "$MOD/printx.sh" 2>/dev/null | cut -d' ' -f1)"
echo "@@MUHASH@@$(sha256sum /data/adb/modules_update/Printx_Rubbish/printx.sh 2>/dev/null | cut -d' ' -f1)"
echo "@@END@@1"
'@
    $pr = Invoke-AdbSh -Script $permScript
    $pout = $pr.Out
    $perms = @([regex]::Matches($pout, '@@P@@(\S+) (\d+)') | ForEach-Object {
            [pscustomobject]@{ F = $_.Groups[1].Value; Mode = $_.Groups[2].Value }
        })
    $notExec = @($perms | Where-Object { [Convert]::ToInt32($_.Mode, 8) -band 0x49 -ne 0x49 })
    Add-R -Layer $L -Id 'L03' -Name '设备端脚本权限正确' -Ok ($notExec.Count -eq 0 -and $perms.Count -ge 4) `
        -Detail $(if ($notExec.Count) { '权限异常: ' + (($notExec | ForEach-Object { "$($_.F)=$($_.Mode)" }) -join ', ') } else { "$($perms.Count) 个脚本实测可执行" })

    $muMode = [regex]::Match($pout, '@@MU@@(\d+)').Groups[1].Value
    $muHash = [regex]::Match($pout, '@@MUHASH@@([0-9a-f]{64})').Groups[1].Value
    $hHash  = [regex]::Match($pout, '@@HASH@@([0-9a-f]{64})').Groups[1].Value
    if ($muMode) {
        Add-R -Layer $L -Id 'L04' -Name '待合入版本与在运行版本同源' -Ok ($muHash -eq $hHash -and $muHash -ne '') `
            -Detail "modules_update printx.sh=$muMode；哈希一致=$(if($muHash -and $muHash -eq $hHash){'是'}else{'否'})"
    }
    else {
        Add-R -Layer $L -Id 'L04' -Name '待合入版本与在运行版本同源' -Ok $true -Level 'INFO' -Detail '无 modules_update 待合并'
    }
}

# ---------- L05 卸载覆盖范围 ----------
$un = Read-Src 'uninstall.sh'
if ($null -eq $un) {
    Add-R -Layer $L -Id 'L05' -Name 'uninstall.sh 停进程覆盖' -Ok $false -Detail 'uninstall.sh 缺失'
}
else {
    $killWatch = $un -match 'printx\.sh watch'
    $killPg    = $un -match 'printx\.sh pg '
    $killCrond = $un -match 'crond -c'
    $childKill = $un -match 'ppid'
    Add-R -Layer $L -Id 'L05' -Name '卸载时先杀看护再杀 crond' `
        -Ok ($killWatch -and $killPg -and $killCrond -and $childKill) `
        -Detail "watch=$killWatch pg=$killPg crond=$killCrond 子进程清理=$childKill（顺序错会把 crond 重新拉起）"
}

# ---------- L06 卸载残留路径 ----------
# 规范要求卸载清掉 /data/adb/<id>/。允许直接写死路径，也允许先定义变量再 rm
# （uninstall.sh 用 PXD=/data/adb/<id> 的写法，并顺带清 v1.8.9 之前的旧固定名目录）。
$runRm = ($un -match 'rm -rf') -and ($un -match ('/data/adb/' + [regex]::Escape($Global:PX_Id)))
$keepConf = $un -match '保留配置'
Add-R -Layer $L -Id 'L06' -Name '卸载清运行时目录、保留用户配置' -Ok ($runRm -and $keepConf) `
    -Detail "清 /data/adb/$($Global:PX_Id)=$runRm 明确保留配置=$keepConf"
