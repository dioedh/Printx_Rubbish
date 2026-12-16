# 整包构建：静态检查 → 打 zip 到 dist\ → 生成 build-info.txt 与 sha256
# 用法： .\pack.ps1
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$src  = Join-Path $root 'build'
$dist = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $dist | Out-Null

$prop = [IO.File]::ReadAllText((Join-Path $src 'module.prop'))
$id   = if ($prop -match '(?m)^id=(.+)$')      { $Matches[1].Trim() } else { throw 'module.prop 缺 id' }
$ver  = if ($prop -match '(?m)^version=(.+)$') { $Matches[1].Trim() } else { throw 'module.prop 缺 version' }
$code = if ($prop -match '(?m)^versionCode=(.+)$') { $Matches[1].Trim() } else { throw 'module.prop 缺 versionCode' }

# 0 产物留存：dist 只留最近 5 个版本（R31）
# 必须跑在 check 之前——check.local.ps1 对"超 5 个"判 FAIL，本脚本 check 非 0 就中止，
# 留存若放在打包之后，包攒到第 6 个时 check 先红、这里永远执行不到，只能手工删。
function Invoke-DistRetention {
    $z = @(Get-ChildItem -LiteralPath $dist -Filter *.zip -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '-v(\d+\.\d+\.\d+)\.zip$' })
    if ($z.Count -le 5) { return }
    $sorted = @($z | Sort-Object { [version](([regex]::Match($_.Name, '-v(\d+\.\d+\.\d+)\.zip$')).Groups[1].Value) })
    $drop = @($sorted[0..($sorted.Count - 6)])
    foreach ($o in $drop) {
        Remove-Item -LiteralPath $o.FullName -Force
        Remove-Item -LiteralPath ($o.FullName + '.sha256') -Force -ErrorAction SilentlyContinue
    }
    Write-Host ("[留存] 清掉 {0} 个旧包，dist 保留最近 5 个版本" -f $drop.Count)
}
Invoke-DistRetention

# 1 静态检查（硬门槛）
& (Join-Path $src 'tools\check.ps1') -Root $src
if ($LASTEXITCODE -ne 0) { throw '静态检查未通过，已中止打包。' }

# 2 打包
$zipPath = Join-Path $dist "Printx_Rubbish-$ver.zip"
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($zipPath, 'Create')
$execNames = @('update-binary', 'updater-script')
Get-ChildItem -LiteralPath $src -Recurse -File | Where-Object {
    $rel = $_.FullName.Substring($src.Length + 1) -replace '\\', '/'
    $rel -notmatch '^(tools|run|dist)/' -and $_.Extension -ne '.md' `
    -and $rel -ne '.upload-baseline' -and $rel -notmatch '^\.git' -and $_.Extension -ne '.tmp'
} | ForEach-Object {
    $rel = $_.FullName.Substring($src.Length + 1) -replace '\\', '/'
    $e = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
    $e.LastWriteTime = $_.LastWriteTime
    $isExec = ($_.Extension -eq '.sh') -or ($execNames -contains $_.Name)
    $e.ExternalAttributes = $(if ($isExec) { 0x81ED } else { 0x81A4 }) -shl 16
    $s = $e.Open(); $fs = [IO.File]::OpenRead($_.FullName); $fs.CopyTo($s); $fs.Dispose(); $s.Dispose()
}

# 工程根不是 git 仓库时 rev-parse 返回 128 并往 stderr 写 fatal。
# 在 $ErrorActionPreference='Stop' 下，native 命令的 stderr 会变成终止性错误（NativeCommandError），
# 脚本当场中断、sha256 与 build-info 都写不出来，调用方还会把「包已生成」误判成打包失败。
# 所以这里局部降级为 Continue，stderr 一并捕获，只取 stdout 第一行当 commit。
$commit = 'none'
Push-Location $root
$eapSave = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
try {
    $c = @(& 'D:\实用软件\Git\cmd\git.exe' rev-parse --short HEAD 2>&1)
    if ($LASTEXITCODE -eq 0 -and $c.Count -ge 1) { $commit = ([string]$c[0]).Trim() }
} finally {
    Pop-Location
    $ErrorActionPreference = $eapSave
    $LASTEXITCODE = 0
}
$bi = "id=$id`nversion=$ver`nversionCode=$code`nbuilt=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`nhost=$env:COMPUTERNAME`ncommit=$commit`n"
$e = $zip.CreateEntry('build-info.txt', [System.IO.Compression.CompressionLevel]::Optimal)
$e.ExternalAttributes = 0x81A4 -shl 16
$w = New-Object IO.StreamWriter($e.Open()); $w.Write($bi); $w.Dispose()
$zip.Dispose()

# 3 校验文件
$h = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLower()
"$h  $(Split-Path $zipPath -Leaf)" | Set-Content -LiteralPath "$zipPath.sha256" -Encoding ascii -NoNewline

# 4 产物留存：打完再收一次尾（可能有人手动往 dist 塞了旧包）
Invoke-DistRetention

Write-Host ("包: {0} ({1} B)" -f $zipPath, (Get-Item -LiteralPath $zipPath).Length)
Write-Host ("sha256: {0}" -f $h)
exit 0
