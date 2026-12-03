# 缓存与空目录清理（Printx_Rubbish）

Magisk 模块：定时清理缓存、日志与空目录，清理系统垃圾，低内存时回收内核缓存。带 KSU WebUI 可视化入口。

## 功能

- 定时清理缓存、日志与空目录（默认每小时，crond 驱动）
- 应用数据默认受保护；删除先进回收站（保留 3 天，上限 2048MB），可还原、可按容量自动腾退
- 演练模式：只统计和记日志，一个文件都不删
- 低内存时按阈值回收内核缓存（`sync` + `drop_caches`，可选 `am kill-all`）
- 调用系统缓存回收（`pm trim-caches`）
- 日志与取证文件按保留天数清理：`/data/anr`、`/data/tombstones`、`/data/system/dropbox`、`/data/log`
- 系统垃圾清理：缩略图、`LOST.DIR`、`.DS_Store`/`Thumbs.db`、`/data/app` 下孤儿 apk
- 可选清理 WebView 缓存、应用数据缓存、临时文件、OTA 残留包，各自独立开关与保留天数
- 清理任务互斥：同一时间只跑一轮，上一轮异常退出留下的锁会被自动接管
- 配置文件随版本升级自动补齐缺失开关，已有值一律不动
- crond 存活看护：crond 意外退出后自动拉起
- idmap 守卫：保护 `/data/resource-cache`，防止 overlay 资源错乱
- KSU WebUI：在 KernelSU / Magisk + KsuWebUI 里直接查看状态、点按钮清理、看最近日志
- 音量上键连按两次打开作者仓库；音量下键连按两次关闭该开关（仅 Magisk 在前台时响应）

## 安装

在 Magisk / KernelSU 中刷入 zip，或执行：

```sh
magisk --install-module Printx_Rubbish-vX.Y.Z.zip
```

安装后重启生效（或热加载 `service.sh`）。

## WebUI

模块自带 `webroot/index.html`。用 KsuWebUI（或其他支持 webroot 的管理器）打开本模块即可：

- 状态区：crond、存活看护、idmap 数量、仓库跳转开关、回收站批次与体积、当前是正式还是演练模式、最近一次清理摘要
- 操作区：立即清理、演练（不删除）、内存回收、开启/关闭仓库跳转、清空回收站、刷新状态
- 点任意操作按钮后，下方显示该次执行的最近日志，能看到具体清理了哪些路径、跳过了哪些

## 配置

配置文件：`/data/media/0/Android/PrintX/清理垃圾/配置文件.conf`

首次运行会生成默认配置，各开关含义见文件内注释。版本升级时缺失的新开关会自动追加到文件末尾，已有配置不会被覆盖。

## 脚本结构

模块只有一个总脚本 `printx.sh`，全部清理、看护、守卫、音量键监听、菜单逻辑都在里面，按子命令分派。`service.sh`（开机）与 `action.sh`（管理器操作按钮）是 Magisk/KernelSU 强制要求固定文件名的入口，各自只有三行，转发给 `printx.sh service` 与 `printx.sh menu`。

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
sh printx.sh status        # 查看运行状态
sh printx.sh on|off        # 开/关仓库跳转
sh printx.sh menu          # 打开管理器里的交互菜单
```

未知子命令直接报错退出，不会误触发清理。

## 注意

- 日志与取证目录只清超过保留天数的文件，目录本身不动。
- `PrintX_AllowAppData` 默认关闭，开启后可能删除应用数据，风险自负。
- `PrintX_KillBg` 默认关闭，开启会无差别清理后台进程。
- `/data/resource-cache` 永久硬禁止，任何配置都不会清理它。

## 作者

Delete&
