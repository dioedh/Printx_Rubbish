# 功能清单

| 功能 | 由谁保证 | 说明 |
|---|---|---|
| 模块文件 | verify | module.prop 可读且 id 为 printx_rubbish |
| 清理脚本 | verify | printx.sh 可执行、语法通过 |
| 配置目录 | verify | /data/media/0/Android/PrintX/清理垃圾 存在 |
| 配置键完整 | verify | 配置文件含不少于 61 个 PrintX_ 键（清理 47 + 守护 14） |
| 运行目录 | verify | 运行期产物落 /data/adb/<模块id>/run，符合骨架 R08（verify.ps1 按此路径找打点） |
| 命中直删 | verify | 缓存与残留命中后当场直删，不入回收站、不占回滚配额 |
| 定时任务 | verify | cron.d/root 已按配置写入 clean 行 |
| 状态输出 | verify | printx.sh status 能输出运行状态 |
| 安全红线 | verify | resource-cache 硬保护在代码里 |
| SDK 残留规则 | verify | printx.sh 含 sdk_residue_scan 与 32 位 hex 嵌套判据 |
| 残留报告 | verify | printx.sh 含 residue_report，孤儿 data 目录命中后直删，可按名单排除 |
| WebView 缓存 | verify | 只清 app_webview 下 Cache/HTTP Cache/CacheStorage；Cookies/Local Storage 不动 |
| 编译缓存 | verify | Code Cache/GPUCache/ShaderCache/DawnCache 等编译产物在硬禁止闸门统一保留，不进任何清理段 |
| 通用缓存 | verify | 外部 Android/data 与内部 data/data 下大包 cache 仅清体积达门槛(MinMB)的（如 Telegram 级 G 缓存）；files/databases/shared_prefs 不碰 |
| 应用内媒体缓存 | verify | 名单根路径（默认 Telegram files/Telegram）下 Video/Images/Documents/Audio/Files/Stories 六类媒体缓存定时直删；同层用户接收目录（如 QQfile_recv）不在清单内，永不触碰 |
| 系统回收站 | verify | .recycle.bin / .Trash / .Trashes 条目按定时轮次清空，只清条目不动目录本身 |
| 空壳目录规则 | verify | 根目录整棵无文件即清；有文件则逐文件判残留，全是才收 |
| 调试残留规则 | verify | 根目录截屏 PNG（整屏尺寸）、界面 dump XML（hierarchy 头）、NSS 证书库（nssPublic/nssPrivate 表名）按内容判定，命中后直删 |
| 开机拉起 | lifecycle | service.sh 写入 run/svc.start |
| 守护引擎 | verify | 采样、分级处置、前台豁免、终止频率上限四段判据都在 printx.sh 里 |
| 守护配置 | verify | 14 项 PrintX_Pg 配置键齐全 |
| 守护进程 | verify | 总开关开启时采样进程存活且心跳新鲜（上限 间隔×3+20 秒） |
| 冻结表 | verify | 冻结表内 pid 全部真实存在，无死 pid 滞留 |
| 分级处置 | manual | 内核/系统只记录、厂商常驻只降权、后台应用可终止、原生守护先降权再暂停，要真造高占用进程，人工抽日志确认 |
| 前台应用豁免 | manual | 依赖真实前台 oom_score_adj 与 top-app cpuset，靶子进程伪造不出 |
| 模块域豁免 | manual | 靶子 exe/cwd/cmdline 指向 /data/adb/modules/ 才生效 |
| 互盯自愈 | manual | 反向看门狗重拉看护、看护重拉采样，需真杀进程才能观察 |
| 冻结超时解冻 | manual | 到期 CONT 靠定时复查，缩短 TTL 后看冻结表出表 |
