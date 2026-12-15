# 模块基线 · 打包前静态检查
# suite: 22
# 用法: .\tools\check.ps1 [-Root <模块目录>]
param([string]$Root = '')

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent $PSScriptRoot
}
# 传进来的目录可能不存在（拼错路径、模块已被移走）。先判存在再 Resolve-Path，
# 否则抛出的是 Resolve-Path 的原始异常，看不出"其实是目录不存在"。
if (-not (Test-Path -LiteralPath $Root -PathType Container)) {
    Write-Output "[FAIL] 模块目录不存在: $Root"
    Write-Output '--- 检查结束: 1 项失败, 0 项警告 ---'
    exit 1
}
# 统一成绝对路径：下面 id 唯一性检查要拿 FullName 与 $Root 比较，
# 传相对路径时永远不相等，会把自己的 module.prop 当成"别的模块"重复计数。
$Root = (Resolve-Path -LiteralPath $Root).Path

$script:fail = 0
$script:warn = 0
$out = New-Object System.Collections.Generic.List[string]

function Add-Result([string]$level, [string]$msg) {
    switch ($level) {
        'FAIL' { $script:fail++; $out.Add("[FAIL] $msg") }
        'WARN' { $script:warn++; $out.Add("[WARN] $msg") }
        default { $out.Add("[ OK ] $msg") }
    }
}

# 页面基线体检：给一份 HTML 跑一遍手机基线判据。
# 第 12 段（webroot/ 里的页面）和模块私有判据（check.local.ps1 里由面板直服的页面）
# 共用这一份——同一条规则抄两遍，改一处漏一处，迟早两边判得不一样。
function Test-PageFile([string]$Path, [string]$Label) {
    $rawHtml = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    $f0 = $script:fail
    $w0 = $script:warn
    # 注释里的示例文字不算数：模板会写「别用 transition: all」这类说明，
    # 直接扫原文会把说明本身判成违规。先去掉 HTML 与 CSS 注释再匹配。
    $h = [regex]::Replace($rawHtml, '<!--.*?-->', ' ', 'Singleline')
    $h = [regex]::Replace($h, '/\*.*?\*/', ' ', 'Singleline')

    # 禁缩放是无障碍缺陷。正解不是放开缩放，而是把输入框字号调到 16px。
    if ($h -match 'user-scalable\s*=\s*["'']?\s*(no|0)|maximum-scale\s*=\s*["'']?\s*1(?:\.0+)?') {
        Add-Result 'FAIL' "$Label 禁用了缩放（user-scalable=no / maximum-scale=1）：无障碍缺陷，正解是把输入框字号调到 16px"
    }
    # transition: all 会把宽高、位移一并动起来，低端机必掉帧。
    if ($h -match 'transition(?:-property)?\s*:\s*[^;]*\ball\b') {
        Add-Result 'FAIL' "$Label 用了 transition: all：宽高和位移会一起动，逐条写清属性"
    }
    # ease-in 起步慢，正好卡在用户盯着看的那一刻（ease-in-out 不在禁止范围）。
    if ($h -match '\bease-in\b(?!\s*-\s*out)') {
        Add-Result 'FAIL' "$Label 用了 ease-in：起步慢，进出场统一换 ease-out"
    }
    # 从无到有在现实里不存在，起手给 0.95-0.97 配淡入。
    if ($h -match 'scale\(\s*0(?:\.0+)?\s*\)') {
        Add-Result 'FAIL' "$Label 用了 scale(0)：改成 scale(0.95-0.97) 配透明度并入"
    }
    # 页面必须离线自包含，引外部资源等于断网白屏。
    $ext = @()
    $ext += [regex]::Matches($h, '<(?:script|img|link|iframe|source|video|audio)\b[^>]*?(?:src|href)\s*=\s*["''](https?://[^"'']+)')
    $ext += [regex]::Matches($h, 'url\(\s*["'']?(https?://[^)\s"'']+)')
    $ext += [regex]::Matches($h, '@import\s+(?:url\()?\s*["'']?(https?://[^);\s"'']+)')
    $bad = @($ext | ForEach-Object { $_.Groups[1].Value } | Where-Object { $_ -notmatch '^https?://(127\.0\.0\.1|localhost)(:\d+)?(/|$)' } | Select-Object -Unique)
    if ($bad.Count -gt 0) {
        Add-Result 'FAIL' ("$Label 引了外部资源：{0}；模块可能没网，断网就是白屏" -f (($bad | Select-Object -First 2) -join ' / '))
    }

    # 下面是「多半出问题」的一档。
    if ($h -notmatch 'viewport-fit\s*=\s*cover') {
        Add-Result 'WARN' "$Label 的 viewport 没写 viewport-fit=cover：env(safe-area-inset-*) 全是 0，内容会被刘海和手势条切掉"
    }
    if ($h -match '\b100vh\b') {
        Add-Result 'WARN' "$Label 用了 100vh：那是最大视口，底部按钮会被地址栏顶到屏幕外，改 100dvh"
    }
    if (($h -match ':hover') -and ($h -notmatch '@media[^{]*hover\s*:\s*hover')) {
        Add-Result 'WARN' "$Label 有 :hover 但没有 @media (hover: hover) and (pointer: fine) 包裹：触摸屏点完状态会粘住"
    }
    if ($h -match 'backdrop-filter') {
        Add-Result 'WARN' "$Label 用了 backdrop-filter：手机 WebView 上掉帧，与稳快准冲突"
    }
    if ($h -notmatch '-webkit-tap-highlight-color') {
        Add-Result 'WARN' "$Label 没设 -webkit-tap-highlight-color：点一下会闪灰块"
    }
    if ($script:fail -eq $f0 -and $script:warn -eq $w0) {
        Add-Result 'OK' "$Label 页面体检通过：手机基线齐全，未发现反模式"
    }
}

# 1) module.prop
$propPath = Join-Path $Root 'module.prop'
$prop = @{}
if (-not (Test-Path -LiteralPath $propPath)) {
    Add-Result 'FAIL' 'module.prop 不存在'
} else {
    foreach ($l in (Get-Content -LiteralPath $propPath -Encoding UTF8)) {
        if ($l -match '^\s*([A-Za-z0-9_.-]+)\s*=(.*)$') { $prop[$Matches[1]] = $Matches[2].Trim() }
    }
    foreach ($k in @('id','name','version','versionCode','author','description')) {
        if (-not $prop.ContainsKey($k) -or [string]::IsNullOrWhiteSpace($prop[$k])) {
            Add-Result 'FAIL' "module.prop 缺少或为空: $k"
        }
    }
    if ($prop.ContainsKey('id')) {
        # 必须用 -cmatch：PowerShell 的 -match 默认忽略大小写，
        # 否则 "BadID" 这类大写 id 会被判成合法，装到手机上目录名就对不上
        if ($prop['id'] -cmatch '^[a-z][a-z0-9._-]*$') { Add-Result 'OK' "id 合法: $($prop['id'])" }
        else { Add-Result 'FAIL' "id 必须小写、无空格、仅 a-z0-9._- : $($prop['id'])" }
    }
    if ($prop.ContainsKey('version')) {
        # 允许可选的 v 前缀：v2.6.3 与 2.6.3 都算合规。Magisk 生态普遍带 v，
        # 强行要求裸数字会让所有历史模块在检查里常红，反而盖住真正的问题。
        # 除最高位外每段只允许一位数字（超 9 向高位进），这是硬规则。
        # 最高位例外：9.9.9 进位后是 10.0.0，硬卡一位会把正常递增判成违规。
        $verText = $prop['version'] -replace '^v', ''
        $segs = $verText -split '\.'
        $bad = @()
        if ($segs.Count -gt 0 -and $segs[0] -notmatch '^\d+$') { $bad += $segs[0] }
        for ($si = 1; $si -lt $segs.Count; $si++) { if ($segs[$si] -notmatch '^\d$') { $bad += $segs[$si] } }
        if ($bad.Count -eq 0) { Add-Result 'OK' "version 分段合规: $($prop['version'])" }
        else { Add-Result 'FAIL' "version 除最高位外每段只能一位数字(0-9)，超 9 需进位（9.9.9 进位为 10.0.0）: $($prop['version'])" }
    }
    if ($prop.ContainsKey('versionCode')) {
        if ($prop['versionCode'] -match '^\d+$') { Add-Result 'OK' "versionCode: $($prop['versionCode'])" }
        else { Add-Result 'FAIL' "versionCode 必须为整数: $($prop['versionCode'])" }
    }
    if ($prop.ContainsKey('updateJson') -and $prop['updateJson'] -notmatch '^$') {
        Add-Result 'WARN' "存在 updateJson，确认它指向你自己的更新源: $($prop['updateJson'])"
    }
    if ($prop.ContainsKey('name') -and $prop['name'] -match 'Template|MMT|示例') {
        Add-Result 'WARN' "name 仍是模板名: $($prop['name'])"
    }
}

# 2) 安装器：三种合法模式，不能一律按 MMT 判
#    - MMT 模式：自带 META-INF/update-binary + updater-script + common/functions.sh，customize.sh 挂 functions.sh
#    - 极简模式：自带 META-INF/update-binary（自己调 install_module）+ updater-script + customize.sh，无 common/
#    - Magisk 原生模式：只有 customize.sh，安装器由 Magisk 自身注入（官方支持）
#    旧实现只认 MMT，导致原生模块与极简自写安装器的模块常红，真正的缺陷反而被淹掉。
$ub = Test-Path -LiteralPath (Join-Path $Root 'META-INF\com\google\android\update-binary')
$us = Test-Path -LiteralPath (Join-Path $Root 'META-INF\com\google\android\updater-script')
$custom = Join-Path $Root 'customize.sh'
$hasCustom = Test-Path -LiteralPath $custom
$hasFunctions = Test-Path -LiteralPath (Join-Path $Root 'common\functions.sh')
$mmtMode = $ub -and $us -and $hasCustom -and $hasFunctions
$minimalMode = $ub -and $us -and $hasCustom -and (-not $hasFunctions)

if ($mmtMode) {
    Add-Result 'OK' 'MMT 模式：安装器、customize.sh 与 common/functions.sh 齐备'
} elseif ($minimalMode) {
    Add-Result 'OK' '极简安装器模式：自带 update-binary 直接调 install_module，无需 common/'
} elseif ($hasCustom) {
    Add-Result 'OK' 'Magisk 原生模式：靠 customize.sh 安装，无需 META-INF（由 Magisk 注入）'
} else {
    Add-Result 'FAIL' '既无 META-INF 安装器，也无 customize.sh，无法安装'
}

# 3) customize.sh 与 functions.sh 挂载：只有 MMT 模式强制要求
if (-not $hasCustom) {
    Add-Result 'FAIL' 'customize.sh 不存在'
} else {
    $txt = Get-Content -LiteralPath $custom -Raw
    if ($mmtMode) {
        if ($txt -match 'functions\.sh') {
            Add-Result 'OK' 'customize.sh 已挂载 common/functions.sh'
        } else {
            Add-Result 'FAIL' 'MMT 模式下 customize.sh 末尾缺少 functions.sh 挂载，安装会失败'
        }
    } else {
        Add-Result 'OK' '非 MMT 模式：customize.sh 自带逻辑，无需 functions.sh'
    }
}

# 4) id 与目录名一致、且整个仓库内唯一
#    两个模块同 id 会装进同一个 /data/adb/modules/<id>，后装的直接覆盖前一个，
#    这是会丢东西的事故，所以判 FAIL 而不是 WARN。
$dirName = Split-Path -Path $Root -Leaf
$parentName = Split-Path -Path (Split-Path -Path $Root -Parent) -Leaf
# 唯一性检查不能只在"父目录叫 modules"时才做：拿 -Root 指向仓库外（模块还没搬进来、
# 或本地另起目录开发）时，旧实现会一声不响地跳过，而重复 id 恰恰在这时最容易发生。
# 改成向上找 modules\ 目录，找到就查；一个都找不到才明确提示跳过。
$modsDir = $null
$probe = Split-Path -Path $Root -Parent
while ($probe) {
    $cand = Join-Path $probe 'modules'
    if ((Test-Path -LiteralPath $cand -PathType Container) -and ((Resolve-Path -LiteralPath $cand).Path -ne $Root)) {
        $modsDir = (Resolve-Path -LiteralPath $cand).Path
        break
    }
    $up = Split-Path -Path $probe -Parent
    if ([string]::IsNullOrEmpty($up) -or $up -eq $probe) { break }
    $probe = $up
}
if ($prop.ContainsKey('id')) {
    if ($parentName -eq 'modules' -and $prop['id'] -ne $dirName) {
        Add-Result 'WARN' "id 与目录名不一致（目录 $dirName / id $($prop['id'])），不影响运行但容易混淆"
    }
    $dup = @()
    if ($modsDir) {
        foreach ($d in (Get-ChildItem -LiteralPath $modsDir -Directory)) {
            if ($d.FullName -eq $Root) { continue }
            $p2 = Join-Path $d.FullName 'module.prop'
            if (-not (Test-Path -LiteralPath $p2)) { continue }
            foreach ($l in (Get-Content -LiteralPath $p2 -Encoding UTF8)) {
                if ($l -match '^\s*id\s*=\s*(.+?)\s*$') {
                    if ($Matches[1] -eq $prop['id']) { $dup += $d.Name }
                }
            }
        }
        if ($dup.Count -gt 0) {
            Add-Result 'FAIL' "id 与其他模块重复，会互相覆盖：$($prop['id']) 也存在于 $($dup -join ', ')"
        } else {
            Add-Result 'OK' "id 在仓库内唯一：$($prop['id'])"
        }
    } else {
        # 独立目录/独立仓库：库里就这一个模块，不存在同 id 覆盖的风险，
        # 报 OK 但把"没查"这件事说明白，不假装查过。
        Add-Result 'OK' '不在骨架仓库 modules\ 下，跳过同仓 id 唯一性检查（独立仓库只有一个模块，无覆盖风险）'
    }
}

# 5) 生命周期脚本
#    MMT 只认这三个名字。写错名字（比如 boot-complete.sh 少了 d）脚本永远不执行，
#    而且不会有任何报错，是最隐蔽的一类失败。
if (Test-Path -LiteralPath (Join-Path $Root 'boot-complete.sh')) {
    Add-Result 'FAIL' '文件名写错：应为 boot-completed.sh（少一个 d），当前文件不会被执行'
}
foreach ($n in @('post-fs-data.sh', 'service.sh', 'boot-completed.sh')) {
    $p = Join-Path $Root $n
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $first = Get-Content -LiteralPath $p -TotalCount 1
    if ($first -notmatch '^#!') {
        Add-Result 'WARN' "$n 首行不是 shebang（MMT 会自动补，原生 Magisk 模式下会失效）"
    } else {
        Add-Result 'OK' "$n 存在，带 shebang"
    }
}

# 6) 危险命令扫描（只在明显会毁设备时报警）
$dangerRules = @(
    @{ Pattern = '(?m)rm\s+-[a-zA-Z]*[rf][a-zA-Z]*\s+/\s*(\*|$)'; Desc = '删除根目录' },
    @{ Pattern = '(?m)>\s*/system/'; Desc = '直接重定向写入 /system（只读分区，必然失败）' },
    @{ Pattern = '(?m)chmod\s+-R\s+777\s+/\s*$'; Desc = '把根目录权限改成 777' }
)
$shellFiles = Get-ChildItem -LiteralPath $Root -Recurse -File |
    Where-Object { $_.Extension -eq '.sh' -and $_.FullName -notlike '*\dist\*' }
foreach ($f in $shellFiles) {
    $txt = Get-Content -LiteralPath $f.FullName -Raw
    foreach ($rule in $dangerRules) {
        if ($txt -match $rule.Pattern) {
            Add-Result 'WARN' ("可疑命令（{0}）：{1}" -f $rule.Desc, $f.Name)
        }
    }
}

# 7) 换行符 / BOM（Windows 上最容易踩的坑）
$scan = Get-ChildItem -LiteralPath $Root -Recurse -File |
    Where-Object { $_.Extension -in @('.sh', '.prop') -or $_.Name -in @('update-binary','updater-script') } |
    Where-Object { $_.FullName -notlike '*\dist\*' -and $_.FullName -notlike '*\tools\*' }

foreach ($f in $scan) {
    $b = [IO.File]::ReadAllBytes($f.FullName)
    $crlf = 0
    for ($i = 1; $i -lt $b.Length; $i++) { if ($b[$i] -eq 10 -and $b[$i-1] -eq 13) { $crlf++ } }
    $bom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
    $rel = $f.FullName.Substring($Root.Length + 1)
    if ($crlf -gt 0) { Add-Result 'FAIL' "CRLF 换行会导致 shell 执行失败: $rel ($crlf 处)" }
    if ($bom) { Add-Result 'FAIL' "文件带 UTF-8 BOM，shell 会报错: $rel" }
}
if ($script:fail -eq 0) { Add-Result 'OK' '换行符与 BOM 检查通过（全部 LF、无 BOM）' }

# 8) 测试/调试/热更脚本不该进包
#    模块包会被 Magisk 整体落到设备上，包内每个 .sh 都是"会在手机上执行"的代码。
#    ccb-test.sh / hotload.sh / pack165.ps1 这类文件留在模块根目录，打包就会一起带上去。
#    只看根目录：子目录里放 lib/、common/ 属于正常结构，递归会大面积误报。
#    .sh 判 FAIL（会真的上设备执行），.ps1/.py 判 WARN（Windows 侧脚本，进包是浪费不算事故）。
$rootFiles = @(Get-ChildItem -LiteralPath $Root -File -ErrorAction SilentlyContinue)
$allowedRootScripts = @(
    'post-fs-data.sh', 'service.sh', 'boot-completed.sh', 'customize.sh',
    'uninstall.sh', 'action.sh', 'build.ps1', 'check.ps1'
)
$badScriptName = '(?i)(^|[-_.])(test|tests|debug|hotload|pack)([-_.]|$)|^(build|pack)[-_.]?(v?\d+)?\.(ps1|py)$'
$sec8 = 0
foreach ($f in $rootFiles) {
    if ($f.Extension -notin @('.sh', '.ps1', '.py')) { continue }
    if ($allowedRootScripts -contains $f.Name) { continue }
    if ($f.Name -match $badScriptName) {
        $sec8++
        if ($f.Extension -eq '.sh') {
            Add-Result 'FAIL' "测试/调试脚本不该进包（会随模块落到设备执行）: $($f.Name)"
        } else {
            Add-Result 'WARN' "构建/测试脚本留在模块根目录: $($f.Name)，确认它不会被发布"
        }
    }
}
# 子目录同样要扫：tools\ 不进包，但仓库里留着诊断/调试脚本一样是垃圾。
# 根目录按白名单放过生命周期脚本，子目录里没有生命周期脚本一说，命中即报。
$subBad = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter *.sh -ErrorAction SilentlyContinue |
    Where-Object { $_.DirectoryName -ne $Root -and $_.FullName -notmatch '\\dist\\' -and $_.Name -match $badScriptName })
foreach ($f in $subBad) {
    $sec8++
    Add-Result 'FAIL' ("子目录里有测试/调试脚本: " + $f.FullName.Substring($Root.Length + 1) + "；仓库只放仓库内容，删掉或移出仓库")
}
if ($sec8 -eq 0) { Add-Result 'OK' '模块根目录无测试/调试/热更脚本残留' }

# 9) description 只写功能，不写版本号
#    版本信息已经在 version / versionCode 里，写进 description 会在模块卡片上重复，
#    而且每次升版都要改两处，极易漂移。
#    判据只看"模块自己的 version 值有没有出现在 description 里"，
#    不用"任意数字点号"去猜：否则"基于 MMT-Extended v3.7"、"支持 IPv4"、
#    "监听 8080"、"蓝牙 5.0" 这类合理技术描述会被全判死，误报比漏报更糟。
if ($prop.ContainsKey('description') -and $prop.ContainsKey('version')) {
    $desc = $prop['description']
    $verVal = $prop['version'] -replace '^v', ''
    # 只有多段版本号（1.0.0）才做比对。单段版本（v3）在描述里和普通数字
    # 分不开，"支持 3 个功能"会被判成写了版本号，误报比漏报更伤人。
    if ($verVal -match '\.') {
        $verPattern = '(?<![\d.])' + [regex]::Escape($verVal) + '(?![\d.])'
        if ($desc -match $verPattern) {
            Add-Result 'FAIL' "description 里重复了模块自己的版本号 $verVal，只写功能: $desc"
        } else {
            Add-Result 'OK' 'description 未含模块版本号'
        }
    }
    if ($desc.Length -gt 120) {
        Add-Result 'FAIL' "description $($desc.Length) 字符，超过 120 上限，模块管理器里读不全"
    } else {
        Add-Result 'OK' "description $($desc.Length) 字符，在 120 以内"
    }
}

# 10) 安装包只放 dist
#     .zip 落在模块根目录会被当成模块内容一起打包，体积翻倍且可能被解包进设备。
$looseZips = @($rootFiles | Where-Object { $_.Extension -eq '.zip' })
if ($looseZips.Count -gt 0) {
    Add-Result 'WARN' ("安装包不该放在模块根目录，统一放 dist\: " + (($looseZips | ForEach-Object { $_.Name }) -join ', '))
}

# 11) 页面入口双向体检
#     正向：Magisk/KSU 的「操作」按钮只认 action.sh。有 webroot/ 却没有 action.sh，
#           等于做了界面没有入口，是实际会踩的坑。
#     反向（对应规范 13.0）：模块自己已经有常驻面板，就不该再叠 webroot/，
#           也不该用浏览器打开页面——一份内容两个入口，用户分不清进哪个，
#           而且会被从管理器拽到外部应用。唯一例外是 am start -n 拉起随模块
#           携带的 WebView 壳，这类判 OK。
#     注意判据只认「自己直服页面的 UI 程序」。mihomo、mosdns 这类只处理数据面的
#     常驻服务监听本机端口，但不是面板，不能拿它当重复入口的证据。
$hasWebroot = Test-Path -LiteralPath (Join-Path $Root 'webroot')
$hasAction = Test-Path -LiteralPath (Join-Path $Root 'action.sh')
if ($hasWebroot -and -not $hasAction) {
    Add-Result 'FAIL' '有 webroot/ 页面但没有 action.sh，「操作」按钮没有入口'
} elseif ($hasAction) {
    $firstLine = Get-Content -LiteralPath (Join-Path $Root 'action.sh') -TotalCount 1
    if ($firstLine -notmatch '^#!') {
        Add-Result 'FAIL' 'action.sh 首行不是 shebang，部分管理器下点「操作」会没反应'
    } else {
        Add-Result 'OK' 'action.sh 存在且带 shebang'
    }
}

# 11.1) 常驻面板识别：树里有可直接执行的 UI 程序（无扩展名二进制/脚本），
#       或生命周期脚本里确实把它起来了。
$panelSignals = @()
$uiNameRx = '^(?:aeui|panelui|ui|panel)$|^(?:aeui|panelui)[-_].*$|[-_](?:ui|panelui)$'
$uiFiles = @(Get-ChildItem -LiteralPath $Root -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Extension -eq '' -and $_.Name -match $uiNameRx })
if ($uiFiles.Count -gt 0) {
    $names = @($uiFiles | ForEach-Object { $_.Name } | Select-Object -Unique | Select-Object -First 2)
    $panelSignals += ('树内有 UI 程序 ' + ($names -join '/'))
}
foreach ($sn in @('post-fs-data.sh', 'service.sh', 'boot-completed.sh')) {
    $sp = Join-Path $Root $sn
    if (-not (Test-Path -LiteralPath $sp)) { continue }
    $st = [IO.File]::ReadAllText($sp, [Text.Encoding]::UTF8)
    if ($st -match '(?m)^(?!\s*#).*\b(?:aeui|panelui)\b') {
        $panelSignals += "$sn 里启动了 UI 服务"
    }
}

if ($panelSignals.Count -gt 0) {
    $sig = (@($panelSignals | Select-Object -Unique) -join '；')
    # 只看非注释行：注释里写「不要 am start」是说明，不是行为。
    $amLines = @()
    if ($hasAction) {
        $actText = [IO.File]::ReadAllText((Join-Path $Root 'action.sh'), [Text.Encoding]::UTF8)
        $amLines = @([regex]::Matches($actText, '(?m)^(?!\s*#).*\bam\s+start[^\r\n]*') | ForEach-Object { $_.Value })
    }
    # 13.0 的唯一例外是「am start -n <包名>/<活动>」拉起随模块携带的 WebView 壳；
    # 用 -a VIEW -d http(s):// 或拉起浏览器包，都是浏览器路径，犯规。
    # 把浏览器包名列出来，防止有人用 -n 显式点名浏览器绕过判据。
    $browserPkgs = '(?i)com\.android\.chrome|com\.chrome$|com\.android\.browser|com\.tencent\.mtt|com\.UCMobile|com\.quark\.browser|org\.mozilla\.firefox|com\.heytap\.browser|com\.coloros\.browser|com\.mi\.globalbrowser|com\.android\.htmlviewer|com\.microsoft\.emmx'
    $toShell = @(); $toBrowser = @()
    foreach ($ln in $amLines) {
        $pm = [regex]::Match($ln, '-n\s+([^/\s]+)/')
        if ($pm.Success -and $pm.Groups[1].Value -notmatch $browserPkgs) { $toShell += $ln } else { $toBrowser += $ln }
    }
    if ($hasWebroot) {
        Add-Result 'FAIL' "已有常驻面板（$sig），又带 webroot/ 页面：同一份内容存了两份，点开可能看到跟面板对不上的旧页面；页面只能由常驻面板直服"
    } elseif ($toBrowser.Count -gt 0) {
        Add-Result 'FAIL' "已有常驻面板（$sig），action.sh 却用浏览器打开页面：会把用户从管理器拽到外部应用；按规范 13.0 改纯函数（只回显状态与面板地址），或用 am start -n 拉起随模块携带的壳"
    } elseif ($toShell.Count -gt 0) {
        Add-Result 'OK' "已有常驻面板（$sig），action.sh 用 am start -n 拉起自带壳：符合规范 13.0 的唯一例外"
    }
}

# 12) 页面体检：webroot/ 里那张页面是给手机浏览器看的，不是桌面网页
#     触摸、视口、安全区、字体膨胀这几件事在桌面浏览器上都看不出来，所以逐条扫源码。
#     判 FAIL 的是「上机必然出问题」的写法；判 WARN 的是「多半出问题、但有正当例外」的写法。
if ($hasWebroot) {
    $pages = @(Get-ChildItem -LiteralPath (Join-Path $Root 'webroot') -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -eq '.html' -or $_.Extension -eq '.htm' })
    if ($pages.Count -eq 0) {
        Add-Result 'FAIL' 'webroot/ 里没有 .html 页面，action.sh 点开是空白'
    }
    foreach ($pg in $pages) {
        Test-PageFile -Path $pg.FullName -Label $pg.Name
    }

    # file:// 在 Android 7+ 跨应用被拦，浏览器也基本不认，点下去多数机器没反应。
    $actPath = Join-Path $Root 'action.sh'
    if (Test-Path -LiteralPath $actPath) {
        $act = [IO.File]::ReadAllText($actPath, [Text.Encoding]::UTF8)
        if (($act -match 'am\s+start[^\r\n]*file://') -and ($act -notmatch '127\.0\.0\.1|localhost')) {
            Add-Result 'WARN' 'action.sh 用 file:// 打开页面：Android 7 起跨应用被拦、浏览器也基本不认，改用 busybox httpd 走 127.0.0.1'
        }
        # 端口必须递推探测：出现 httpd 却只写得出一个端口字面量，就是把端口写死了。
        # 多模块同机时谁先点谁占端口，写死单端口后起的那个服务起不来，浏览器打开的却是别人页面。
        if ($act -match 'httpd') {
            $colonPorts = [regex]::Matches($act, ':(\d{4,5})') | ForEach-Object { $_.Groups[1].Value }
            $rangePorts = [regex]::Matches($act, '\b(1808\d)\b') | ForEach-Object { $_.Groups[1].Value }
            $actPorts = @($colonPorts + $rangePorts | Select-Object -Unique)
            if ($actPorts.Count -lt 2) {
                Add-Result 'FAIL' 'action.sh 用 httpd 却只写了一个端口号：端口必须从 18080-18089 递推探测空闲端口，写死单端口多模块同机会打架'
            } else {
                Add-Result 'OK' "action.sh 端口为递推探测（$($actPorts.Count) 个候选端口）"
            }
        }
    }
}

# 13) 生命周期脚本里的 MODPATH / MODDIR / MODID
#    分三种写法，三种待遇不一样：
#      - 硬编码绝对路径（/data/adb/modules/xxx）：模块改名或换位置后必然指错目录，
#        删文件、写配置全落空且不报错，直接判 FAIL。
#      - 裸赋值 ${0%/*}：能用，但原生 Magisk 模式（没有 common/functions.sh）启动时
#        并不会注入这三个变量（实测 /proc/<pid>/environ 里只有 PWD=/），
#        裸赋值等于把注入值覆盖掉，换到 MMT 环境反而丢掉了安装期注入的路径。判 WARN，
#        建议改成兜底写法。
#      - 兜底写法 : "${MODDIR:=${0%/*}}"：有注入用注入值，没有才自己算，是骨架模板
#        自己的写法，判 OK。旧版把这种也当"自己声明"判 WARN，与模板冲突。
$lifecycle = @('post-fs-data.sh', 'service.sh', 'boot-completed.sh', 'uninstall.sh', 'action.sh')
$sec12 = 0
$sec12fallback = 0
foreach ($n in $lifecycle) {
    $p = Join-Path $Root $n
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $idx = 0
    foreach ($line in (Get-Content -LiteralPath $p -Encoding UTF8)) {
        $idx++
        if ($line -match '\$\{(MODPATH|MODDIR|MODID):=') { $sec12fallback++; continue }
        if ($line -match '^\s*(?:export\s+)?(MODPATH|MODDIR|MODID)\s*=\s*(.+?)\s*$') {
            $sec12++
            $varName = $Matches[1]
            $varVal = $Matches[2]
            if ($varVal -match '\$\{?0') {
                $hint = ': "${' + $varName + ':=' + '${0%/*}}"'
                Add-Result 'WARN' ("{0} 第 {1} 行裸赋值 {2}：原生 Magisk 模式启动时不注入该变量，建议改成 {3}" -f $n, $idx, $varName, $hint)
            } else {
                Add-Result 'FAIL' ("{0} 第 {1} 行把 {2} 写死成 {3}，模块改名或换装载位置后必然指错目录" -f $n, $idx, $varName, $varVal)
            }
        }
    }
}
if ($sec12 -eq 0) {
    if ($sec12fallback -gt 0) {
        Add-Result 'OK' ("生命周期脚本用兜底写法取模块路径（$sec12fallback 处），有注入用注入、没有自己算")
    } else {
        Add-Result 'OK' '生命周期脚本未自行声明 MODPATH/MODDIR/MODID'
    }
}

# 14) post-fs-data 阶段不许阻塞
#    这个阶段 Magisk 要等脚本返回才继续后面的挂载，超过约 10 秒会明显拖慢开机，
#    严重时被判为启动超时。sleep 是最常见的写法，先拦这一种。
$pfd = Join-Path $Root 'post-fs-data.sh'
if (Test-Path -LiteralPath $pfd) {
    $sleepHits = @()
    $idx = 0
    foreach ($line in (Get-Content -LiteralPath $pfd -Encoding UTF8)) {
        $idx++
        if ($line -match '^\s*[^#]*\bsleep\b') { $sleepHits += $idx }
    }
    if ($sleepHits.Count -gt 0) {
        Add-Result 'WARN' ("post-fs-data.sh 有 sleep（第 " + ($sleepHits -join ', ') + " 行），此阶段阻塞上限约 10 秒，耗时逻辑应放 service.sh")
    } else {
        Add-Result 'OK' 'post-fs-data.sh 无 sleep 阻塞'
    }
}

# 15) 动态检测打点是否完整
#    tools/verify.ps1 靠 run/<stage>.start / .end 判断"这一段跑没跑、卡在哪一步"。
#    生命周期脚本里没有打点，装上去只能报"未见执行记录"，测不出模块的运行效果。
#    判 WARN 不判 FAIL：删掉打点模块照样能跑，只是失去动态检测能力。
$stageMap = @(
    @('post-fs-data.sh', 'pfd'),
    @('service.sh', 'svc'),
    @('boot-completed.sh', 'boot')
)
$noMark = @()
foreach ($sm in $stageMap) {
    $p = Join-Path $Root $sm[0]
    if (-not (Test-Path -LiteralPath $p)) { continue }
    $txt = Get-Content -LiteralPath $p -Raw -Encoding UTF8
    if ($txt -notmatch ('\b' + [regex]::Escape($sm[1]) + '\.start\b')) { $noMark += $sm[0] }
}
if ($noMark.Count -gt 0) {
    Add-Result 'WARN' ("缺少动态检测打点，装上去测不出运行效果: " + ($noMark -join ', '))
} else {
    Add-Result 'OK' '生命周期打点完整，可用 tools/verify.ps1 做运行时检测'
}

# 16) 效果验收脚本 verify.sh
#    骨架只校验协议，不校验内容：文件必须在，且至少有一条「名称|OK|说明」格式的输出。
#    没有它，装上去只能证明"模块跑起来了"，证明不了"功能可用"。
#    注释行不算，避免交个只带说明的空壳也能过。
$probePath = Join-Path $Root 'verify.sh'
if (-not (Test-Path -LiteralPath $probePath)) {
    Add-Result 'FAIL' '缺少 verify.sh：装上去无法验收功能效果（从 模块基线 取模板，按格式写自己的检查）'
} else {
    $ptxt = Get-Content -LiteralPath $probePath -Raw -Encoding UTF8
    $pLines = @($ptxt -split "`n" | Where-Object { $_ -match '^\s*[^#\s][^|]*\|(OK|FAIL)\|' })
    if ($pLines.Count -eq 0) {
        Add-Result 'FAIL' 'verify.sh 里没有任何「名称|OK|说明」格式的输出，等于空壳，功能仍未验收'
    } else {
        Add-Result 'OK' ("verify.sh 已提供 {0} 条验收项" -f $pLines.Count)
        if ($ptxt -match '骨架自带的保底自检') {
            Add-Result 'WARN' 'verify.sh 仍是骨架模板，没写自己的检查：能打包，但功能验收形同虚设'
        }
    }
}

# 17) 功能清单与验收项的对应
#     features.md 里标记为 verify 的功能，必须在 verify.sh 里有同名检查项。
#     这一项防的是"沉默通过"：模块加了新功能但没人加检查，套件不会报错，
#     结果一路全绿，而那条功能从来没被验证过。
$featPath = Join-Path $Root 'features.md'
if (-not (Test-Path -LiteralPath $featPath)) {
    Add-Result 'WARN' '缺少 features.md 功能清单：无从核对新功能有没有对应检查项'
} else {
    $ftxt = Get-Content -LiteralPath $featPath -Raw -Encoding UTF8
    $need = @()
    foreach ($ln in ($ftxt -split "`n")) {
        if ($ln -match '^\|\s*([^|]+?)\s*\|\s*verify\s*\|') { $need += $Matches[1].Trim() }
    }
    if ($need.Count -eq 0) {
        Add-Result 'WARN' 'features.md 里没有标记为 verify 的功能行'
    } else {
        $vtxt = if (Test-Path -LiteralPath $probePath) { Get-Content -LiteralPath $probePath -Raw -Encoding UTF8 } else { '' }
        $missing = @()
        # 认两种写法：直接 echo "名称|OK|说明"，或者 ok "名称" "说明" 这类封装函数。
        # 旧实现只认前一种字面串，逼着模块把每个检查拆成多行重复 echo，等于为了让检查
        # 通过而牺牲脚本结构——检查该迁就正常写法，不是反过来。
        foreach ($n in $need) {
            $esc = [regex]::Escape($n)
            $literal = ($vtxt -match ($esc + '\|(OK|FAIL)\|'))
            $helper = ($vtxt -match ("(?m)(?:^|[\s;{])(?:ok|ng|fail|pass)\s+[""']" + $esc + "[""']"))
            if (-not $literal -and -not $helper) { $missing += $n }
        }
        if ($missing.Count -gt 0) {
            Add-Result 'FAIL' ('features.md 里这些功能在 verify.sh 里没有对应检查项：' + ($missing -join '、'))
        } else {
            Add-Result 'OK' ('功能清单 ' + $need.Count + ' 项，都有对应验收项')
        }
    }
}

# 18) 落位规范：运行期产物只进 /data/adb/<id>/，不许散落
#     一个模块只有两个目录跟它有关：模块目录 /data/adb/modules/<id> 放代码，
#     数据目录 /data/adb/<id> 放打点、日志、缓存。模块目录升级时整体替换，
#     往里写运行数据等于每次升级都丢一次；写到别处则卸载后没人清理。
#     下面四类位置最容易留下清不掉的残留，直接判失败。
$scanSh = @()
$scanSh += @(Get-ChildItem -LiteralPath $Root -File -Filter *.sh -ErrorAction SilentlyContinue)
$scanSh += @(Get-ChildItem -LiteralPath $Root -Recurse -File -Filter *.sh -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notlike '*\common\*' -and $_.FullName -notlike '*\META-INF\*' })
$scanSh = @($scanSh | Sort-Object FullName -Unique)

$placeFail = @()
$rules = @(
    @{ Pat = '(?m)>>?\s*/sdcard';             Desc = '往 /sdcard 写文件' },
    @{ Pat = '(?m)mkdir\s+(?:-p\s+)?/sdcard';  Desc = '在 /sdcard 建目录' },
    @{ Pat = '(?m)>>?\s*/storage/';            Desc = '往 /storage 写文件' },
    @{ Pat = '(?m)mkdir\s+(?:-p\s+)?/storage/'; Desc = '在 /storage 建目录' },
    @{ Pat = '(?m)>>?\s*/system/';             Desc = '直接写 /system（应走 systemless）' }
)
$oldRunMark = @()
foreach ($f in $scanSh) {
    $ln = 0
    foreach ($line in (Get-Content -LiteralPath $f.FullName -Encoding UTF8)) {
        $ln++
        # 只剔除整行注释、以及"空白 + #"起的行尾注释。不能按 # 一刀切：
        # 字符串里的 # 会被当成注释起点，echo "#x" >> /sdcard/a 这种就漏检了。
        $code = $line -replace '^\s*#.*$', '' -replace '\s+#.*$', ''
        if ([string]::IsNullOrWhiteSpace($code)) { continue }
        foreach ($r in $rules) {
            if ($code -match $r.Pat) { $placeFail += ("{0}:{1} {2}" -f $f.Name, $ln, $r.Desc) }
        }
        if ($code -match '\$\{?MODDIR\}?/run') { $oldRunMark += $f.Name }
    }
}
if ($placeFail.Count -gt 0) {
    Add-Result 'FAIL' ('运行期写到了禁止位置（卸载后最容易留下清不掉的残留）: ' + ($placeFail -join '；'))
} else {
    Add-Result 'OK' '未发现向 /sdcard、/storage、/system 直接写入'
}

if ($oldRunMark.Count -gt 0) {
    Add-Result 'WARN' ('打点仍写在模块目录：' + (($oldRunMark | Sort-Object -Unique) -join '、') + '（应改成 /data/adb/<id>/run，模块目录升级会整体替换）')
} else {
    Add-Result 'OK' '打点写在模块数据目录，不在模块目录里'
}

# /data/local/tmp 只适合一次性的临时文件：整个脚本出现过、却没有任何对应删除，提示一下
$tmpFiles = @()
foreach ($f in $scanSh) {
    if (-not (Test-Path -LiteralPath $f.FullName)) { continue }
    $code = @((Get-Content -LiteralPath $f.FullName -Encoding UTF8) | Where-Object { $_ -notmatch '^\s*#' })
    $lit = @($code | Where-Object { $_ -match '/data/local/tmp' -and $_ -notmatch '\$\{[^}]*:-/data/local/tmp' })
    $clr = @($code | Where-Object { $_ -match '\brm\b|trap ' })
    if ($lit.Count -gt 0 -and $clr.Count -eq 0) { $tmpFiles += $f.Name }
}
if ($tmpFiles.Count -gt 0) {
    Add-Result 'WARN' ('这些脚本用了 /data/local/tmp 但没有对应删除：' + (($tmpFiles | Sort-Object -Unique) -join '、') + '（临时文件用完必须清）')
} else {
    Add-Result 'OK' '/data/local/tmp 未被长期占用'
}

# 19) 模块私有判据（扩展点）
#     一个模块只能有一份 check.ps1，而模块自己的判据没法写在这份文件里——骨架一升级，
#     整份文件被覆盖，私有判据就跟着没了（历史真事：autoegress 的私有段一旦被覆盖，
#     「薄壳必须真的在包里」这类判据就静默消失，检查照绿）。所以留这个扩展点：
#     模块把私有判据放在 tools\check.local.ps1，本脚本跑到这里 dot-source 它。
#     dot-source 在同一作用域执行，里面可以直接用 $Root、$out、Add-Result。
#     约定：骨架升级只覆盖 check.ps1，check.local.ps1 永不覆盖——
#     公共判据归骨架、私有判据归模块，两边分开放，升级与私有互不影响。
$localCheck = Join-Path $PSScriptRoot 'check.local.ps1'
if (Test-Path -LiteralPath $localCheck) {
    $localFail0 = $script:fail
    . $localCheck
    if ($script:fail -eq $localFail0) {
        Add-Result 'OK' '模块私有判据（tools\check.local.ps1）全部通过'
    }
}

# 20) 规范铁律对账（改规范必须带判据）
#     发布规范.md 的「铁律」节是一张表：编号 | 铁律 | 谁保证 | 判据。
#     光写条款不写判据，条款等于没写——这一段就是防这个：
#     ① 表必须存在，且不少于 20 条；
#     ② 标「机器」的行，判据列必须真的指向 check.ps1 / release-check.ps1 / verify.ps1 之一；
#     ③ 「谁保证」只许三种写法，别自创第四种。
#     规范文件不在仓库里（模块被单独拷出去）时跳过，不算失败。
$specPath = $null
$d = Get-Item -LiteralPath $Root
for ($i = 0; $i -lt 4 -and $null -ne $d; $i++) {
    $cand = Join-Path $d.FullName '发布规范.md'
    if (Test-Path -LiteralPath $cand) { $specPath = $cand; break }
    $d = $d.Parent
}
if ($null -eq $specPath) {
    Add-Result 'OK' '未找到发布规范.md（模块单独拷出去时正常），跳过铁律对账'
} else {
    $spText = [IO.File]::ReadAllText($specPath, [Text.Encoding]::UTF8)
    $blk = [regex]::Match($spText, '<!--\s*铁律:start\s*-->(.*?)<!--\s*铁律:end\s*-->', 'Singleline')
    if (-not $blk.Success) {
        Add-Result 'FAIL' '发布规范.md 缺少「铁律」表（<!-- 铁律:start --> … <!-- 铁律:end -->）'
    } else {
        $total = 0
        $cntMachine = 0
        $cntBoth = 0
        $cntHuman = 0
        $bad = New-Object System.Collections.Generic.List[string]
        $noGate = New-Object System.Collections.Generic.List[string]
        foreach ($line in ($blk.Groups[1].Value -split "`n")) {
            if ($line -notmatch '^\s*\|\s*(R\d{2})\s*\|') { continue }
            $total++
            $cells = @($line.Trim().Trim('|') -split '\|' | ForEach-Object { $_.Trim() })
            if ($cells.Count -lt 4) { $bad.Add($cells[0]); continue }
            $who = $cells[2]
            switch ($who) {
                '机器'     { $cntMachine++ }
                '机器+人'  { $cntBoth++ }
                '只能人守' { $cntHuman++ }
                default    { $bad.Add($cells[0] + '(' + $who + ')'); continue }
            }
            if ($who -eq '机器' -and $cells[3] -notmatch '(check|release-check|verify)\.ps1') { $noGate.Add($cells[0]) }
        }
        if ($total -lt 20) { Add-Result 'FAIL' ("发布规范.md 铁律只有 {0} 条，少于 20 条" -f $total) }
        if ($bad.Count -gt 0) { Add-Result 'FAIL' ('铁律「谁保证」写错，只许 机器 / 机器+人 / 只能人守: ' + (($bad | Sort-Object -Unique) -join '、')) }
        if ($noGate.Count -gt 0) { Add-Result 'FAIL' ('标「机器」的铁律没指向具体判据脚本: ' + (($noGate | Sort-Object -Unique) -join '、')) }
        if ($total -ge 20 -and $bad.Count -eq 0 -and $noGate.Count -eq 0) {
            Add-Result 'OK' ("规范铁律 {0} 条对账通过（机器 {1} / 机器+人 {2} / 只能人守 {3}）" -f $total, $cntMachine, $cntBoth, $cntHuman)
        }
    }
}
# 21) 单一真源与仓库卫生（索引不复述、目录不套娃、记录不逆序、不存非仓库内容、不空等）
#     同一份事实存两处，手抄的那份必然过期，而且不会报错。已出过的四件事：
#     大纲.md 写「# suite 4」而脚本早到 13；大纲漏收 AGENTS.md 与 templates\；
#     CHANGELOG 的 2026-12-12 被切成两段、中间夹着 12-11 与「更早」；
#     modules\autoegress 里出现 common\common\、META-INF\META-INF\、zygisk\zygisk\。
#     这一段只查"复制品"：复制品没有更新机制，所以它必然会腐坏。
#     ① 索引里不许出现套件号数字，只许指向脚本首行；
#     ② 仓库根的 .md 必须在索引里出现过（漏收就提醒，不阻断）；
#     ③ 不许同名目录套同名目录（X\X），那是 Copy-Item 拷进已存在目录的典型后果；
#     ④ 变更记录按日期倒序、同一天不许两段、单行不许超 300 字符；
#     ⑤ 仓库里只放仓库内容：散落物与临时产物命名一律不许留在仓库目录；
#     ⑥ 检测段不许空等周期：2 秒以上的 Start-Sleep 一律判失败，改为触发一次代码路径再验；
#     ⑦ 模块的检测套件不许落后于骨架：落后就是新判据没进这个模块；
#     ⑧ 升满 5 个版本没上传仓库就提醒（基线在模块目录 .upload-baseline）。
#     索引不在（模块被单独拷出去）时整段跳过，不算失败。
$idxPath = $null
$d3 = Get-Item -LiteralPath $Root
for ($i = 0; $i -lt 4 -and $null -ne $d3; $i++) {
    $cand = Join-Path $d3.FullName '大纲.md'
    if (Test-Path -LiteralPath $cand) { $idxPath = $cand; break }
    $d3 = $d3.Parent
}
if ($null -eq $idxPath) {
    Add-Result 'OK' '未找到 大纲.md（模块单独拷出去时正常），跳过单一真源对账'
} else {
    $idxText = [IO.File]::ReadAllText($idxPath, [Text.Encoding]::UTF8)
    $repoRoot = Split-Path -Parent $idxPath

    # ① 索引复述了套件号：数字是副本，必然与脚本首行脱节
    $dupSuite = [regex]::Matches($idxText, '#\s*suite\s*:?\s*\d+')
    if ($dupSuite.Count -gt 0) {
        Add-Result 'FAIL' ('大纲.md 复述了套件号（' + (($dupSuite | ForEach-Object { $_.Value }) -join '、') + '）：数字只许存在脚本首行，索引只能写"见脚本首行"')
    } else {
        Add-Result 'OK' '索引未复述套件号（套件号只有脚本首行一处）'
    }

    # ② 仓库根的 .md 没进索引：新加文档最容易漏的就是这一处
    $missMd = New-Object System.Collections.Generic.List[string]
    foreach ($mf in (Get-ChildItem -LiteralPath $repoRoot -File -Filter *.md -ErrorAction SilentlyContinue)) {
        if ($mf.Name -eq '大纲.md') { continue }
        if ($idxText -notmatch [regex]::Escape($mf.Name)) { $missMd.Add($mf.Name) }
    }
    if ($missMd.Count -gt 0) {
        Add-Result 'WARN' ('仓库根这些 .md 没在大纲.md 里出现：' + (($missMd | Sort-Object) -join '、') + '（新文件要进索引）')
    } else {
        Add-Result 'OK' '仓库根的 .md 都已进索引'
    }

    # ③ 同名目录套同名目录：把 X 拷进已存在的 X 里就会多一层，打包会原样带上手机
    #    扫两处：被检模块根 + 仓库根。只扫模块根会漏——真事出在仓库根 modules\autoegress 下
    $nestHit = New-Object System.Collections.Generic.List[string]
    $scanRoots = @($Root)
    if ($repoRoot -and ($repoRoot.TrimEnd('\') -ne $Root.TrimEnd('\'))) { $scanRoots += $repoRoot }
    foreach ($sr in $scanRoots) {
        foreach ($dir in (Get-ChildItem -LiteralPath $sr -Recurse -Directory -Force -ErrorAction SilentlyContinue)) {
            if ($dir.FullName -match '\\\.git\\|\\dist\\|\\deps\\|\\node_modules\\|\\\.tmp_') { continue }
            if (Test-Path -LiteralPath (Join-Path $dir.FullName $dir.Name) -PathType Container) {
                $nestHit.Add($dir.FullName.Substring($sr.Length + 1).Replace('\', '/') + '/' + $dir.Name)
            }
        }
    }
    if ($nestHit.Count -gt 0) {
        Add-Result 'FAIL' ('出现同名目录套同名目录（Copy-Item 拷进已存在目录的后果，打包会带上）: ' + (($nestHit | Sort-Object -Unique) -join '、'))
    } else {
        Add-Result 'OK' '目录没有同名套层'
    }

    # ④ 变更记录：日期必须严格递减（同一天只留一段），单行不许太长
    $clPath = Join-Path $repoRoot 'CHANGELOG.md'
    if (-not (Test-Path -LiteralPath $clPath)) {
        Add-Result 'OK' '未找到 CHANGELOG.md，跳过变更记录对账'
    } else {
        $cl = @(Get-Content -LiteralPath $clPath -Encoding UTF8)
        $dates = @()
        foreach ($l in $cl) { if ($l -match '^##\s+(\d{4}-\d{2}-\d{2})') { $dates += $Matches[1] } }
        $badOrder = New-Object System.Collections.Generic.List[string]
        for ($k = 1; $k -lt $dates.Count; $k++) {
            if ([string]::CompareOrdinal($dates[$k], $dates[$k - 1]) -ge 0) {
                $badOrder.Add(('{0} → {1}' -f $dates[$k - 1], $dates[$k]))
            }
        }
        if ($badOrder.Count -gt 0) {
            Add-Result 'FAIL' ('变更记录日期没有严格倒序（同一天也不许两段）: ' + (($badOrder | Sort-Object -Unique) -join '、'))
        } else {
            Add-Result 'OK' ('变更记录日期倒序、无重复段（共 ' + $dates.Count + ' 天）')
        }
        $longLines = New-Object System.Collections.Generic.List[string]
        $ln = 0
        foreach ($l in $cl) { $ln++; if ($l.Length -gt 300) { $longLines.Add("第 $ln 行 $($l.Length) 字符") } }
        if ($longLines.Count -gt 0) {
            Add-Result 'WARN' ('变更记录有超长单行（一条记录应分条写）: ' + (($longLines | Select-Object -First 5) -join '、'))
        } else {
            Add-Result 'OK' '变更记录没有超长单行'
        }
    }

    # ⑤ 仓库里只放仓库内容：不进版本控制的东西，一律不许留在仓库目录
    #    两类：未被跟踪且未被忽略的散落物；临时产物命名（.tmp_* / *.bak / *.orig / *~，即使被忽略也算）
    if (-not (Test-Path -LiteralPath (Join-Path $repoRoot '.git')) -or -not (Get-Command git -ErrorAction SilentlyContinue)) {
        Add-Result 'OK' '不在 git 仓库内或缺 git，跳过"只放仓库内容"检查'
    } else {
        $stray = New-Object System.Collections.Generic.List[string]
        foreach ($t in (Get-ChildItem -LiteralPath $repoRoot -Force -ErrorAction SilentlyContinue)) {
            if ($t.Name -eq '.git') { continue }
            if ($t.Name -match '^\.tmp_|\.bak$|\.orig$|~$') { $stray.Add($t.Name + '（临时产物命名）') }
        }
        foreach ($l in (& git -C $repoRoot status --porcelain --untracked-files=all 2>$null)) {
            if ($l -match '^\?\?\s+(.+)$') {
                $nm = $Matches[1].Trim('"')
                if ($stray -notcontains $nm) { $stray.Add($nm + '（未跟踪也未忽略）') }
            }
        }
        if ($stray.Count -gt 0) {
            Add-Result 'FAIL' ('仓库目录里有不属于仓库的内容，直接删或挪到仓库外: ' + (($stray | Select-Object -First 5) -join '、'))
        } else {
            Add-Result 'OK' '仓库里只有仓库内容（无散落物、无临时产物）'
        }
    }

    # ⑥ 检测段不许空等周期：等一个周期说明"没抓到"，应直接触发一次代码路径再验
    #    Start-Sleep 只允许小值（<2 秒，用于落盘/刷缓冲）；2 秒以上一律视为空等
    $sleepHit = New-Object System.Collections.Generic.List[string]
    foreach ($sf in (Get-ChildItem -LiteralPath $Root -Recurse -File -Filter *.ps1 -ErrorAction SilentlyContinue)) {
        $ln2 = 0
        foreach ($l in (Get-Content -LiteralPath $sf.FullName -Encoding UTF8)) {
            $ln2++
            if ($l -match 'Start-Sleep\s+-Seconds\s+(\d+)' -and [int]$Matches[1] -ge 2) {
                $sleepHit.Add(($sf.Name + ':' + $ln2))
            } elseif ($l -match 'Start-Sleep\s+-MilliSeconds\s+(\d+)' -and [int]$Matches[1] -ge 2000) {
                $sleepHit.Add(($sf.Name + ':' + $ln2))
            }
        }
    }
    if ($sleepHit.Count -gt 0) {
        Add-Result 'FAIL' ('检测段在空等周期（应改为直接触发一次代码路径再验）: ' + (($sleepHit | Select-Object -First 5) -join '、'))
    } else {
        Add-Result 'OK' '检测段没有 2 秒以上的空等'
    }

    # ⑦ 模块的检测套件落后于骨架：落后就意味着新判据没进这个模块，等于那段规范对它不存在
    $skCheck = Join-Path $repoRoot '模块基线\tools\check.ps1'
    $myCheck = Join-Path $Root 'tools\check.ps1'
    if ((Test-Path -LiteralPath $skCheck) -and (Test-Path -LiteralPath $myCheck) -and
        ((Resolve-Path -LiteralPath $myCheck).Path -ne (Resolve-Path -LiteralPath $skCheck).Path)) {
        $skN = 0
        $myN = 0
        $m1 = Select-String -LiteralPath $skCheck -Pattern '^# suite:\s*(\d+)' | Select-Object -First 1
        if ($m1) { $skN = [int]$m1.Matches[0].Groups[1].Value }
        $m2 = Select-String -LiteralPath $myCheck -Pattern '^# suite:\s*(\d+)' | Select-Object -First 1
        if ($m2) { $myN = [int]$m2.Matches[0].Groups[1].Value }
        if ($myN -lt $skN) {
            Add-Result 'WARN' ("检测套件落后于骨架（模块 $myN / 骨架 $skN）：新判据没进这个模块，用 tools\sync-to-module.ps1 同步")
        } elseif ($myN -gt $skN) {
            Add-Result 'WARN' ("检测套件比骨架还新（模块 $myN / 骨架 $skN）：该把改动回抬骨架了")
        } else {
            Add-Result 'OK' "检测套件与骨架同步（$myN）"
        }
    }

    # ⑧ 升了 5 个版本还没上传仓库：提醒不能靠人记，得有个数
    #    基线写在模块目录的 .upload-baseline（上次上传时的 versionCode），由 tools\mark-uploaded.ps1 写入。
    $mp = Join-Path $Root 'module.prop'
    $isSkel = ($Root.TrimEnd('\') -eq (Join-Path $repoRoot '模块基线').TrimEnd('\'))
    if ($isSkel) {
        Add-Result 'OK' '骨架自身不做上传提醒（它随仓库一起传，版本不递增）'
    } elseif (Test-Path -LiteralPath $mp) {
        $curCode = 0
        $mc = Select-String -LiteralPath $mp -Pattern '^\s*versionCode\s*=\s*(\d+)' | Select-Object -First 1
        if ($mc) { $curCode = [int]$mc.Matches[0].Groups[1].Value }
        $blf = Join-Path $Root '.upload-baseline'
        if ($curCode -le 0) {
            Add-Result 'OK' '没有 versionCode，跳过上传提醒'
        } elseif (-not (Test-Path -LiteralPath $blf)) {
            Add-Result 'WARN' ("没有上传基线（当前 versionCode $curCode）：跑一次 tools\mark-uploaded.ps1 记下起点，之后每升 5 个版本会提醒上传")
        } else {
            $base = 0
            $bt = (Get-Content -LiteralPath $blf -Raw).Trim()
            if ($bt -match '^\d+$') { $base = [int]$bt }
            $gap = $curCode - $base
            if ($base -le 0) {
                Add-Result 'WARN' '上传基线文件内容不是数字，重跑 tools\mark-uploaded.ps1'
            } elseif ($gap -ge 5) {
                Add-Result 'WARN' ("已升 $gap 个版本未上传仓库（基线 $base → 当前 $curCode）：该把模块推上去了；推完跑 tools\mark-uploaded.ps1 记新基线")
            } elseif ($gap -lt 0) {
                Add-Result 'WARN' ("当前 versionCode $curCode 低于上传基线 $base：版本回退了，确认基线是否该重记")
            } else {
                Add-Result 'OK' ("距上次上传升了 $gap 个版本（基线 $base → 当前 $curCode，满 5 个提醒）")
            }
        }
    }
}
# 22) 零引用与死代码（R26）
#     死在仓库里的东西比死代码更贵：它不进包，永远不会报错，只会一直骗人。
#     已出过的事：tools\diag_net.sh ~ diag_net5.sh 五个诊断脚本零引用；
#     guard.sh 的 core_port_ok 被 core_alive 取代后仍留在代码里；
#     common\functions.sh 的 prop_process 是 Magisk 模板遗留；dns-filter 的 stop_mosdns 无人调用。
#     ① 文件级：生命周期入口与套件入口之外，.sh/.ps1 在全模块（.sh/.ps1/.md/.json/.prop/.txt）
#        出现 0 次即 FAIL。tools\ 不因"不进包"而豁免——仓库只放仓库内容。
#     ② 函数级：`name() {` 有定义、全模块只有定义处一次命中即 WARN
#        （shell 可以 eval / source / 变量拼名，静态判死会误伤，所以不判 FAIL）。
$lifecycleNames = @('service.sh', 'post-fs-data.sh', 'boot-completed.sh', 'customize.sh', 'uninstall.sh', 'action.sh', 'verify.sh', 'build.ps1', 'check.ps1', 'check.local.ps1')
# 手动入口：靠人敲的脚本没有调用点，按名字登记，否则会被误判成死代码。
# 只许登记人直接执行的工具，业务逻辑脚本不许往这里加。
$manualEntry = @('install.ps1', 'deploy.ps1', 'mark-uploaded.ps1', 'release-check.ps1', 'run-3x.ps1', 'selftest-check.ps1', 'sync-to-module.ps1', 'verify-upload.ps1')
$lifecycleNames = @($lifecycleNames + $manualEntry)
$codeFiles = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Include *.sh,*.ps1 -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\dist\\|\\\.git\\' })
$textFiles = @(Get-ChildItem -LiteralPath $Root -Recurse -File -Include *.sh,*.ps1,*.md,*.json,*.prop,*.txt -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch '\\dist\\|\\\.git\\' })
$corpus = @{}
foreach ($f in $textFiles) { $corpus[$f.FullName] = [IO.File]::ReadAllText($f.FullName) }
$deadFiles = 0
foreach ($f in $codeFiles) {
    if ($lifecycleNames -contains $f.Name) { continue }
    $hit = 0
    foreach ($k in $corpus.Keys) {
        if ($k -eq $f.FullName) { continue }
        if ($corpus[$k] -match [regex]::Escape($f.Name)) { $hit++ }
    }
    if ($hit -eq 0) {
        $deadFiles++
        Add-Result 'FAIL' ("零引用文件（死代码）: " + $f.FullName.Substring($Root.Length + 1) + "；要么删掉，要么让入口真的用起来")
    }
}
if ($deadFiles -eq 0) { Add-Result 'OK' '无零引用文件：每个 .sh/.ps1 都被别处引用' }

$shFiles = @($codeFiles | Where-Object { $_.Extension -eq '.sh' })
$shCorpus = ($shFiles | ForEach-Object { $corpus[$_.FullName] }) -join "`n"
$defs = @{}
foreach ($f in $shFiles) {
    $body = $corpus[$f.FullName]
    if ([string]::IsNullOrWhiteSpace($body)) { continue }
    foreach ($m in [regex]::Matches($body, '(?m)^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{')) {
        $n = $m.Groups[1].Value
        if (-not $defs.ContainsKey($n)) { $defs[$n] = $f.Name }
    }
}
$deadFns = 0
foreach ($n in $defs.Keys) {
    $c = ([regex]::Matches($shCorpus, '(?<![A-Za-z0-9_])' + [regex]::Escape($n) + '(?![A-Za-z0-9_])')).Count
    if ($c -le 1) {
        $deadFns++
        Add-Result 'WARN' ("疑似死函数: $n（定义于 " + $defs[$n] + "），全模块只有定义处一处命中；确认没被 eval/source 动态调用就删掉")
    }
}
if ($deadFns -eq 0) { Add-Result 'OK' ("函数对账通过：" + $defs.Count + " 个定义都有调用点") }

# 23) shell 语法（R27）
#     sh -n 只解析不执行。语法错误的现场是"模块装上了但不启动"，排查代价最高。
#     解释器优先级：本机 Git 的 sh → PATH 里的 sh → 都没有就 WARN 跳过（不许静默通过）。
# Git for Windows 不一定装在 C:\Program Files\Git：先问 git 自己装在哪，再顺着它找 sh。
# 写死路径的第一版在真机上就是"没装 Git"，把整项静默跳过了。
$shExe = $null
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if ($gitCmd) {
    $gd = Split-Path -Parent $gitCmd.Source
    $gu = Split-Path -Parent $gd
    foreach ($cand in @((Join-Path $gd 'sh.exe'), (Join-Path $gu 'bin\sh.exe'), (Join-Path $gu 'usr\bin\sh.exe'))) {
        if (Test-Path -LiteralPath $cand) { $shExe = $cand; break }
    }
}
if (-not $shExe) {
    foreach ($cand in @('C:\Program Files\Git\bin\sh.exe', 'C:\Program Files\Git\usr\bin\sh.exe', 'C:\Program Files (x86)\Git\bin\sh.exe')) {
        if (Test-Path -LiteralPath $cand) { $shExe = $cand; break }
    }
}
if (-not $shExe) { $g2 = Get-Command sh -ErrorAction SilentlyContinue; if ($g2) { $shExe = $g2.Source } }
if (-not $shExe) {
    Add-Result 'WARN' '本机没有 sh（未装 Git for Windows），跳过 shell 语法检查：这一项必须补上，语法错误装到手机上才暴露'
} else {
    $badSyn = 0
    foreach ($f in $shFiles) {
        $r = & $shExe -n $f.FullName 2>&1
        if ($LASTEXITCODE -ne 0) {
            $badSyn++
            $first = (@($r | Where-Object { "$_" -match '\S' }) | Select-Object -First 1)
            Add-Result 'FAIL' ("shell 语法错误: " + $f.FullName.Substring($Root.Length + 1) + " → " + "$first")
        }
    }
    if ($badSyn -eq 0) { Add-Result 'OK' ("shell 语法通过：" + $shFiles.Count + " 个 .sh 全部 sh -n 无错") }
}

# 24) 单实例与资源看护（R28）
#     双实例是隐形的：两个进程都活着，抢同一个端口/锁文件，现象是随机不可用。
#     已出过：加速器 dnsfilter 两个实例相隔 5 秒启动，白名单从此不生效。
#     ① 派生常驻进程（nohup / setsid / 后台 &）的模块必须有二选一：
#        目录锁（mkdir 抢锁 / flock）或 argv 身份校验（读 /proc/<pid>/cmdline 比对）；二者皆无判 FAIL。
#     ② 派生了常驻进程但没有内存看护（VmRSS / RSS）判 WARN：不会立刻坏，但会慢慢拖死设备。
$spawnPat = 'nohup\s|setsid\s|start-stop-daemon|&\s*$'
$lockPat = 'mkdir\s+[^\n]*lock|flock|exec\s+9>|set\s+-C|lockd'
$identPat = '/proc/[^\n]*cmdline|is_guard|\bargv\b'
$rssPat = 'VmRSS|RSS|rss'
$shAll = ''
foreach ($f in $shFiles) { $shAll += $corpus[$f.FullName] + "`n" }
$spawns = [bool]($shAll -match $spawnPat)
if (-not $spawns) {
    Add-Result 'OK' '未派生常驻进程（纯安装期模块），单实例与资源看护不适用'
} else {
    $hasLock = [bool]($shAll -match $lockPat)
    $hasIdent = [bool]($shAll -match $identPat)
    if ($hasLock -or $hasIdent) {
        $how = @()
        if ($hasLock) { $how += '目录锁' }
        if ($hasIdent) { $how += 'argv 身份校验' }
        Add-Result 'OK' ('常驻进程有单实例保护：' + ($how -join ' + '))
    } else {
        Add-Result 'FAIL' '派生了常驻进程，却既没有目录锁也没有 argv 身份校验：重复启动会产生双实例，抢端口/抢锁后表现为随机不可用'
    }
    if ($shAll -match $rssPat) {
        Add-Result 'OK' '有内存看护代码（VmRSS / RSS）'
    } else {
        Add-Result 'WARN' '派生了常驻进程，但没有内存看护（VmRSS / RSS）：内核跑飞时没人拉回来（mosdns 曾涨到 7.45 GB 拖死设备）'
    }
}

# 25) IPv6 与卸载残留（R29）
#     ① 承载 DNS/代理的模块不处理 IPv6，v6 流量会绕过分流直连出去——"加速了但没完全加速"，
#        现象是"部分站点能开、部分打不开"，最难判断。
#        判据要先看模块到底碰不碰网络：只派生常驻进程、但脚本里没有任何防火墙/路由/DNS 改写的
#        清理类模块（例如缓存清理），v6 流量根本不经过它，要求它写 v6 处理是凑数。
#     ② 运行数据在 /data/adb/<id>/ 或 /data/adb/<固定名>/，卸载模块目录不会带走它，uninstall.sh 必须清掉。
$propPath = Join-Path $Root 'module.prop'
$mid = ''
if (Test-Path -LiteralPath $propPath) {
    foreach ($ln in Get-Content -LiteralPath $propPath) { if ($ln -match '^id=(.+)$') { $mid = $Matches[1].Trim() } }
}
$netPat = '(?i)iptables|ip6tables|ip\s+rule|ip\s+route|dnsmasq|mosdns|resolv\.conf|/proc/sys/net|sing-box|mihomo|clash'
$carriesNet = [bool]($shAll -match $netPat)
if ($shAll -match '(?i)ipv6|ip6tables|disable_ipv6|ENABLE_V6|:\s*AAAA') {
    Add-Result 'OK' '脚本里有 IPv6 处理（ipv6 / ip6tables / disable_ipv6 / ENABLE_V6 / AAAA）'
} elseif ($spawns -and $carriesNet) {
    Add-Result 'WARN' '脚本里没有任何 IPv6 处理：承载 DNS/代理的模块应显式关闭或接管 v6，否则 v6 流量绕过分流'
} elseif ($spawns) {
    Add-Result 'OK' '有常驻进程但不改防火墙/路由/DNS，不承载网络流量，IPv6 不适用'
} else {
    Add-Result 'OK' '纯安装期模块，不承载流量，IPv6 不适用'
}
$uni = Join-Path $Root 'uninstall.sh'
if (-not (Test-Path -LiteralPath $uni)) {
    Add-Result 'FAIL' '缺少 uninstall.sh：/data/adb/<id>/ 下的运行数据卸载后不会被清理，会一直留在设备上'
} else {
    $ut = [IO.File]::ReadAllText($uni)
    if ($ut -match 'rm\s+-rf\s+[^\n]*/data/adb/|\$DATA|MODPATH') {
        Add-Result 'OK' 'uninstall.sh 会清理运行数据（/data/adb/ 下的模块数据目录）'
    } else {
        Add-Result 'WARN' 'uninstall.sh 里没看到清 /data/adb/ 下模块数据的语句：确认卸载后运行数据是否残留'
    }
}

# 26) 检测套件自检（R30）
#     判据本身也会坏：改一行正则，原来能抓的东西就抓不到，而且不会有任何报错。
#     R21~R29 每条都用手工探针验过（假套层、假 Start-Sleep、假 .tmp_、假零引用文件），
#     这些探针必须固化成脚本，否则下次改判据等于没有回归。
$selfTest = $null
$d4 = Get-Item -LiteralPath $Root
for ($i = 0; $i -lt 4 -and $null -ne $d4; $i++) {
    $cand2 = Join-Path $d4.FullName 'tools\selftest-check.ps1'
    if (Test-Path -LiteralPath $cand2) { $selfTest = $cand2; break }
    $d4 = $d4.Parent
}
if ($null -eq $selfTest) {
    Add-Result 'WARN' '没找到 tools\selftest-check.ps1（模块单独拷出去时正常）：判据没有反向回归，改判据前必须补回来'
} else {
    $stTxt = [IO.File]::ReadAllText($selfTest)
    $miss = @()
    foreach ($k in @('零引用', 'shell 语法', '单实例', 'IPv6', '卸载', '套层', '逆序', '.tmp_', 'Start-Sleep', '产物留存')) {
        if ($stTxt -notmatch [regex]::Escape($k)) { $miss += $k }
    }
    if ($miss.Count -gt 0) {
        Add-Result 'WARN' ('selftest-check.ps1 覆盖面不全，缺：' + ($miss -join '、') + '；判据改了但探针没跟上')
    } else {
        Add-Result 'OK' '检测套件自检脚本在位，十类探针齐全'
    }
}
# 27) 产物留存（R31）
#     dist\ 里每打一次包攒一个，实测 autoegress 攒到 54 个 1.8 GB、dns-filter 41 个 263 MB。
#     要留的是能回滚的量：最近 5 个版本。多出来的不删，这里就红。
#     排序按文件名里的语义版本，不按修改时间——包拷来拷去时间会乱，版本号不会。
$distDir2 = Join-Path $Root 'dist'
if (Test-Path -LiteralPath $distDir2) {
    $zips2 = @(Get-ChildItem -LiteralPath $distDir2 -Filter *.zip -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '-v(\d+\.\d+\.\d+)\.zip$' })
    if ($zips2.Count -gt 5) {
        $sorted2 = @($zips2 | Sort-Object { [version](([regex]::Match($_.Name, '-v(\d+\.\d+\.\d+)\.zip$')).Groups[1].Value) })
        $keep2 = @($sorted2[($sorted2.Count - 5)..($sorted2.Count - 1)])
        $over2 = @($sorted2 | Where-Object { $keep2 -notcontains $_ })
        Add-Result 'FAIL' ("dist 只留最近 5 个版本，多出 " + $over2.Count + " 个：" + (($over2 | Select-Object -First 6 | ForEach-Object { $_.Name }) -join '、') + "；删掉旧的，或跑一次 build.ps1 让它自动清")
    } else {
        Add-Result 'OK' ("dist 产物 " + $zips2.Count + " 个，未超 5 个版本")
    }
    # 认不出命名的包既不进留存排序、也数不进 5 个里：留着就会一辈子藏在规则外。
    # 这里一律点名，逼人改名或删掉，不设兼容分支。
    $odd2 = @(Get-ChildItem -LiteralPath $distDir2 -Filter *.zip -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '-v\d+\.\d+\.\d+\.zip$' })
    if ($odd2.Count -gt 0) {
        Add-Result 'FAIL' ("dist 里有认不出命名的 zip：" + (($odd2 | Select-Object -First 6 | ForEach-Object { $_.Name }) -join '、') + "；改成 <id>-v<主>.<次>.<修>.zip 或删掉")
    }
}

# 28) 输出
$out | ForEach-Object { Write-Output $_ }
Write-Output ("--- 检查结束: {0} 项失败, {1} 项警告 ---" -f $script:fail, $script:warn)
if ($script:fail -gt 0) { exit 1 } else { exit 0 }
