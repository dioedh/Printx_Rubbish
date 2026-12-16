# 清理守护（Printx_Rubbish）

Magisk 模块：定时清理缓存、日志、空目录与各类残留，低内存时回收内核缓存，并常驻采样 `/proc` 分级处置高占用进程。
无页面、无按钮入口、无浏览器唤起，装完后台自动跑。

## 功能

- 定时清理缓存、日志与空目录（默认每 12 小时，crond 驱动）
- 命中即直删：缓存与残留当场删掉，不进回收站、不占回滚配额——这些都是可重建数据
- 应用数据受保护：只清 `cache` 子目录，`files` / `databases` / `shared_prefs` 一律不碰；`PrintX_AllowAppData` 默认关闭
- 通用缓存按体积门槛：外部 `Android/data/*/cache` 与内部 `/data/data/<pkg>/cache` 只清达门槛的（Telegram 这类 G 级缓存在名单内按轮次直清）
- 应用内媒体缓存：名单根路径下 Video / Images / Documents / Audio / Files / Stories 六类定时直删；同层的用户接收目录（如 `QQfile_recv`）永不触碰
- WebView 缓存：只清 `Cache` / `HTTP Cache` / `CacheStorage`，Cookies 与 Local Storage 不动
- 编译缓存永久保留：Code Cache / GPUCache / ShaderCache / DawnCache 进硬禁止闸门，任何清理段都不碰
- 系统回收站：`.recycle.bin` / `.Trash` / `.Trashes` 的条目按轮次清空，目录本身保留
- 系统垃圾：缩略图、`LOST.DIR`、`.DS_Store` / `Thumbs.db`、`/data/app` 下的孤儿 apk
- 日志与取证：`/data/anr`、`/data/tombstones`、`/data/system/dropbox`、`/data/log` 按保留天数清理
- 空壳目录：整棵子树无文件即清；还有文件时逐个判残留，全是残留才收
- 第三方 SDK 残留：按 32 位 hex 嵌套判据扫 SDK 自建目录
- 调试残留：根目录截屏 PNG、界面 dump XML、NSS 证书库按内容判定后删除，保留期内不动
- 残留报告：每轮把判定结果写进 `残留报告.txt`，看清删了什么、跳过了什么
- 清理任务互斥：同一时间只跑一轮，上一轮异常退出的锁会被自动接管
- 配置随版本升级自动补齐缺失开关，已有值一律不动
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

几道闸门：前台应用按 `oom_score_adj` 与 top-app cpuset 双重豁免；任意来自 `/data/adb/modules/` 的进程一律只记录；同一进程每小时终止次数有上限，10 分钟内终止过多会转观察模式；冻结表按 pid + 启动时刻认人，避免 pid 复用误伤；采样进程用 `pg.lock` 原子锁保证单实例，抢到锁先收掉孤儿实例。

进程模型：`printx.sh pg` 采样常驻，`printx.sh watch` 同时看护 crond 与该采样进程（心跳滞留就重拉），`printx.sh pgwatch` 反向看门狗盯 watch。关掉总开关 `PrintX_PgEnable=false` 即整套退出，清理功能不受影响。

## 安装

在 Magisk / KernelSU / APatch 中刷入 zip，或执行：

```sh
magisk --install-module Printx_Rubbish-vX.Y.Z.zip
```

安装后重启生效，也可以热加载 `service.sh`。模块装完后台运行，无界面、无按钮入口。

## 配置

配置文件：`/data/media/0/Android/PrintX/清理垃圾/配置文件.conf`

首次运行生成默认配置，各开关含义见文件内注释。版本升级时缺失的新开关自动追加到文件末尾，已有配置不会被覆盖。

## 脚本结构

模块只有一个总脚本 `printx.sh`，清理、crond 看护、idmap 守卫、进程守护采样与处置全部在里面，按子命令分派。`service.sh`（开机引导）是 Magisk / KernelSU 固定文件名入口，只有几行，转发给 `printx.sh service`。

## 命令

```sh
sh printx.sh                # 执行一轮清理
sh printx.sh dry            # 演练模式，只记日志不删
sh printx.sh trim           # 仅做系统缓存回收
sh printx.sh mem            # 仅做内存回收
sh printx.sh report         # 输出最近一次摘要
sh printx.sh check <路径>    # 判断某个路径会不会被清理
sh printx.sh sdk            # 仅扫 SDK 残留
sh printx.sh hollow         # 仅扫空壳目录
sh printx.sh dbg            # 仅扫调试残留
sh printx.sh status         # 查看运行状态
sh printx.sh pg             # 启动进程守护采样（常驻，正常由开机引导拉起）
sh printx.sh pg_once        # 一次性诊断：按累计 CPU 排前 25 名，只读不动手
sh printx.sh pg_unfreeze    # 批量解冻冻结表内的进程
```

未知子命令直接报错退出，不会误触发清理。

## 注意

- 日志与取证目录只清超过保留天数的文件，目录本身不动。
- `PrintX_AllowAppData` 默认关闭，开启后可能删除应用数据，风险自负。
- `PrintX_KillBg` 默认关闭，开启会无差别清理后台进程。
- `/data/resource-cache` 永久硬禁止，任何配置都不会清理它。
- 编译缓存（Code Cache 等）永久保留，不提供开关。

## 作者

Delete&
