# 清理守护（Printx_Rubbish）

Magisk 模块：定时清理缓存、日志、空目录与各类残留，低内存时回收内核缓存。无页面、无浏览器唤起，装完自动跑。

## 功能

- 定时清理缓存、日志与空目录（默认每 12 小时，crond 驱动）
- 应用数据默认受保护；删除先进回收站（保留 3 天，上限 2048MB），可还原、可按容量自动腾退
- 演练模式：只统计和记日志，一个文件都不删
- 低内存时按阈值回收内核缓存（`sync` + `drop_caches`，可选 `am kill-all`）
- 调用系统缓存回收（`pm trim-caches`）
- 日志与取证文件按保留天数清理：`/data/anr`、`/data/tombstones`、`/data/system/dropbox`、`/data/log`
- 系统垃圾清理：缩略图、`LOST.DIR`、`.DS_Store`/`Thumbs.db`、`/data/app` 下孤儿 apk
- 可选清理 WebView 缓存、应用数据缓存、临时文件、OTA 残留包，各自独立开关与保留天数
- 空壳目录：整棵子树没有任何文件即清；目录里还有文件时逐个判残留，全是残留才收
- 孤儿数据目录：应用卸载后留在 `Android/data` 的残留目录进回收站，可走名单排除
- 第三方 SDK 残留：按 32 位 hex 嵌套判据扫 SDK 自建目录
- 调试残留：根目录截屏 PNG、界面 dump XML、NSS 证书库按内容判定后收走，保留期内不动
- 残留报告：每轮把判定结果写进 `残留报告.txt`，看清楚删了什么、跳过了什么
- 清理任务互斥：同一时间只跑一轮，上一轮异常退出留下的锁会被自动接管
- 配置文件随版本升级自动补齐缺失开关，已有值一律不动
- crond 存活看护：crond 意外退出后自动拉起
- idmap 守卫：保护 `/data/resource-cache`，防止 overlay 资源错乱
- 进程守护：每 3 分钟（180 秒）只读采样 `/proc`，按类别分级处置高占用进程（见下节）

## 进程守护

常驻采样，只读 `/proc` 算 CPU 差分，按进程类别分级处置，越靠前越温和：

| 类别 | 处置 |
|---|---|
| 内核 / 系统进程 | 只记录，不动手 |
| 厂商常驻（oplus / miui / qti 等） | 只降优先级（renice 19 + 后台 cpuset） |
| 后台应用 | 可终止，系统会自行重启；前台与可见应用永远豁免 |
| 原生守护 / 失控脚本 | 先降优先级，再 `SIGSTOP` 暂停，到期自动解冻复查 |

几道闸门：前台应用按 `oom_score_adj` 与 top-app cpuset 双重豁免；任意来自 `/data/adb/modules/` 的进程一律只记录；同一进程每小时终止次数有上限，10 分钟内终止过多会转观察模式；冻结表按 pid + 启动时刻认人，避免 pid 复用误伤。

进程模型：`printx.sh pg` 采样常驻，`printx.sh watch` 同时看护 crond 与该采样进程（心跳滞留就重拉），`printx.sh pgwatch` 反向看门狗盯 watch。关掉总开关 `PrintX_PgEnable=false` 即整套退出，清理功能不受影响。

## 安装

在 Magisk / KernelSU / APatch 中刷入 zip，或执行：

```sh
magisk --install-module Printx_Rubbish-vX.Y.Z.zip
```

安装后重启生效（或热加载 `service.sh`）。管理器的「操作」按钮执行一轮清理并回显结果，不打开任何页面。

## 配置

配置文件：`/data/media/0/Android/PrintX/清理垃圾/配置文件.conf`

首次运行会生成默认配置，各开关含义见文件内注释。版本升级时缺失的新开关会自动追加到文件末尾，已有配置不会被覆盖。

## 脚本结构

模块只有一个总脚本 `printx.sh`，清理、crond 看护、idmap 守卫、进程守护采样与处置全部在里面，按子命令分派。`service.sh`（开机）与 `action.sh`（管理器操作按钮）是 Magisk / KernelSU 强制要求固定文件名的入口，各自只有几行，分别转发给 `printx.sh service` 与 `printx.sh action`。

## 命令

```sh
sh printx.sh               # 执行一轮清理
sh printx.sh dry           # 演练模式，只记日志不删
sh printx.sh trim          # 仅做系统缓存回收
sh printx.sh mem           # 仅做内存回收
sh printx.sh report        # 生成最近一次摘要
sh printx.sh check <路径>  # 判断某个路径会不会被清理
sh printx.sh trash         # 查看回收站
sh printx.sh restore <批次> # 还原某批次
sh printx.sh purge all     # 清空回收站
sh printx.sh sdk           # 仅扫 SDK 残留
sh printx.sh hollow        # 仅扫空壳目录
sh printx.sh dbg           # 仅扫调试残留
sh printx.sh status        # 查看运行状态
sh printx.sh pg            # 启动进程守护采样（常驻，正常由开机引导拉起）
sh printx.sh pg_once       # 一次性诊断：按累计 CPU 排前 25 名，只读不动手
sh printx.sh pg_unfreeze   # 批量解冻冻结表内的进程
```

未知子命令直接报错退出，不会误触发清理。

## 注意

- 日志与取证目录只清超过保留天数的文件，目录本身不动。
- `PrintX_AllowAppData` 默认关闭，开启后可能删除应用数据，风险自负。
- `PrintX_KillBg` 默认关闭，开启会无差别清理后台进程。
- `/data/resource-cache` 永久硬禁止，任何配置都不会清理它。

## 作者

Delete&
