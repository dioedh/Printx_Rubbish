# 模块私有判据（骨架 check.ps1 第 19 段 dot-source 执行，永不覆盖）
#
# 为什么需要这一份：
#   骨架第 27 段（R31 产物留存）只看 $Root\dist，而本工程的包落在 build\ 的上一级
#   ..\dist，那条判据在这里永远扫不到 —— 包攒到几十个也不会有人拦。R31 的口径是
#   「dist 只留最近 5 个版本包」，位置不同不等于可以豁免，所以在这里按同一口径补判。

$projDist = Join-Path (Split-Path -Parent $Root) 'dist'
if (Test-Path -LiteralPath $projDist) {
    $projZips = @(Get-ChildItem -LiteralPath $projDist -Filter *.zip -File -ErrorAction SilentlyContinue)
    $verZips = @($projZips | Where-Object { $_.Name -match '-v(\d+\.\d+\.\d+)\.zip$' })
    $oddZips = @($projZips | Where-Object { $_.Name -notmatch '-v\d+\.\d+\.\d+\.zip$' })

    if ($verZips.Count -gt 5) {
        $sorted = @($verZips | Sort-Object { [version](([regex]::Match($_.Name, '-v(\d+\.\d+\.\d+)\.zip$')).Groups[1].Value) })
        $over = @($sorted[0..($sorted.Count - 6)])
        Add-Result 'FAIL' ("..\dist 只留最近 5 个版本（R31），多出 " + $over.Count + " 个：" +
            (($over | Select-Object -First 6 | ForEach-Object { $_.Name }) -join '、') + "；跑一次 pack.ps1 会自动清")
    } else {
        Add-Result 'OK' ("..\dist 产物 " + $verZips.Count + " 个，未超 5 个版本（R31）")
    }

    # 认不出命名的包不进留存排序、也数不进 5 个里，留着就是藏在规则外，一律点名。
    if ($oddZips.Count -gt 0) {
        Add-Result 'FAIL' ("..\dist 里有认不出命名的 zip：" +
            (($oddZips | Select-Object -First 6 | ForEach-Object { $_.Name }) -join '、') +
            "；改成 Printx_Rubbish-v<主>.<次>.<修>.zip 或删掉")
    }
}
