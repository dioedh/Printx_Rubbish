<#
.SYNOPSIS
    本模块的判据反向回归入口：把骨架的探针脚本指向本模块自己的 check.ps1。

.DESCRIPTION
    骨架的 tools\selftest-check.ps1 会复制一份骨架到临时目录，逐个埋已知缺陷，
    再跑 check.ps1 看有没有点名。探针没红，说明判据已经失效（改了正则却没跟上）。

    那一份脚本依赖骨架仓库的目录结构（它要读 模块基线\tools\check.ps1 与规范文件），
    直接拷进模块跑不起来，所以这里只做一层薄包装：调用骨架里那份，把 -Check 指向
    本目录的 check.ps1。模块目录不 clone 骨架时，先 git pull dioedh/root-module-baseline。

    骨架那份里的探针（全部随骨架更新，这里只转发，不重复实现）：

        零引用文件 / shell 语法 / 单实例与 IPv6 / 卸载残留 / 套层目录 /
        逆序变更记录 / .tmp_ 临时产物 / Start-Sleep 空等 / 产物留存（dist 只留最近 5 个）

    注意：本模块的变更记录文件名是 `变更记录.md`，不是 `CHANGELOG.md`，
    「逆序变更记录」那条探针在本模块不会命中（骨架脚本找不到文件就跳过），
    跑完整自检时会显示为漏检 —— 这是预期内的，其余探针必须全命中。

.EXAMPLE
    .\tools\selftest-check.ps1
.EXAMPLE
    .\tools\selftest-check.ps1 -Only IPv6
#>
param(
    [switch]$Keep,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'

$check = Join-Path $PSScriptRoot 'check.ps1'
if (-not (Test-Path -LiteralPath $check)) { throw "找不到本模块的 check.ps1：$check" }

$skelSelf = 'D:\工作流目录\模块开发基线\tools\selftest-check.ps1'
if (-not (Test-Path -LiteralPath $skelSelf)) {
    throw "找不到骨架探针脚本：$skelSelf（先把 dioedh/root-module-baseline clone 下来）"
}

# 显式命名参数调用。这里不用 @argList splat：splat 首项以 - 开头时，
# 某些 PowerShell 版本会把 '-Check' 本身当值绑给 $Check（实测报「找不到 check.ps1：-Check」）。
if ($Keep -and $Only) {
    & $skelSelf -Check $check -Keep -Only $Only
} elseif ($Keep) {
    & $skelSelf -Check $check -Keep
} elseif ($Only) {
    & $skelSelf -Check $check -Only $Only
} else {
    & $skelSelf -Check $check
}
exit $LASTEXITCODE
