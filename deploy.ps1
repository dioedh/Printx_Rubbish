# 一键热装机：取 dist 最新包 → push → 停旧进程 → 落新目录 → 设权限 → 拉起 → 自检
# 用法： .\deploy.ps1                （用 dist 里最新的 zip）
#        .\deploy.ps1 -Zip xxx.zip
#        .\deploy.ps1 -Device 192.168.1.60:5555
param([string]$Zip, [string]$Device = '192.168.1.60:5555')
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$adb  = 'C:\Users\83845\platform-tools\adb.exe'

if (-not $Zip) {
    $Zip = (Get-ChildItem -LiteralPath (Join-Path $root 'dist') -Filter 'Printx_Rubbish-v*.zip' -File |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
}
if (-not $Zip -or -not (Test-Path -LiteralPath $Zip)) { throw '找不到安装包' }

$prop = [IO.File]::ReadAllText((Join-Path $root 'build\module.prop'))
$id   = if ($prop -match '(?m)^id=(.+)$') { $Matches[1].Trim() } else { throw 'module.prop 缺 id' }

Write-Host "包: $Zip" -ForegroundColor DarkGray
Write-Host "id: $id" -ForegroundColor DarkGray
& $adb -s $Device push $Zip /data/local/tmp/pxmod.zip | Out-Null

$script = @"
MOD=/data/adb/modules/$id
for p in `$(ps -A -o pid,args 2>/dev/null | grep "`$MOD/" | grep -v grep | awk '{print `$1}'); do kill -9 "`$p" 2>/dev/null; done
for p in `$(ps -A -o pid,args 2>/dev/null | grep "/data/adb/modules/Printx_Rubbish/" | grep -v grep | awk '{print `$1}'); do kill -9 "`$p" 2>/dev/null; done
sleep 1
rm -rf "`$MOD" /data/adb/modules/Printx_Rubbish
mkdir -p "`$MOD"
cd "`$MOD" || exit 1
/data/adb/magisk/busybox unzip -o /data/local/tmp/pxmod.zip >/dev/null 2>&1 || { echo UNZIP_FAIL; exit 2; }
find "`$MOD" -type d -exec chmod 755 {} \;
find "`$MOD" -type f -exec chmod 644 {} \;
for f in printx.sh service.sh action.sh customize.sh uninstall.sh verify.sh META-INF/com/google/android/update-binary META-INF/com/google/android/updater-script; do chmod 755 "`$MOD/`$f" 2>/dev/null; done
mkdir -p "/data/media/0/Android/PrintX/清理垃圾"
chmod 755 /data/media/0/Android/PrintX "/data/media/0/Android/PrintX/清理垃圾" 2>/dev/null
sh "`$MOD/service.sh"
sleep 4
echo '--- procs ---'
ps -A -o pid,args 2>/dev/null | grep -E "printx.sh|crond -c" | grep -v grep
echo '--- verify ---'
sh "`$MOD/verify.sh"
rm -f /data/local/tmp/pxmod.zip
"@

$bytes = [Text.UTF8Encoding]::new($false).GetBytes(($script -replace "`r`n", "`n") + "`n")
$bytes | & $adb -s $Device shell "su -c 'sh -s'" 2>&1
