# 缓存与空目录清理（Printx_Rubbish）

Magisk 模块：每小时定时清理缓存、日志、空目录与系统垃圾，低内存时回收内核缓存。

## 功能

- 定时清理缓存、日志与空目录（默认每小时）
- 应用数据默认受保护；删除先进回收站（保留 3 天，上限 2048MB）
- 低内存时按阈值回收内核缓存（`sync` + `drop_caches`，可选 `am kill-all`）
- 调用系统缓存回收（`pm trim-caches`）
- 日志与取证文件按保留天数清理：`/data/anr`、`/data/tombstones`、`/data/system/dropbox`、`/data/log`
- 系统垃圾清理：缩略图、`LOST.DIR`、`.DS_Store`/`Thumbs.db`、`/data/app` 下孤儿 apk
- crond 存活看护：crond 意外退出后 60 秒内自动拉起
- 音量上键连按两次打开作者仓库；音量下键连按两次关闭该开关

## 安装

在 Magisk 中刷入 zip，或执行：

```sh
magisk --install-module 缓存与空目录清理-vX.Y.Z.zip
```

安装后重启生效（或热加载 `service.sh`）。

## 配置

配置文件：`/data/media/0/Android/PrintX/清理垃圾/配置文件.conf`

首次运行会生成默认配置，各开关含义见文件内注释。

## 命令

```sh
sh PrintX.sh            # 执行一轮清理
sh PrintX.sh dry        # 演练模式，只记日志不删
sh PrintX.sh mem        # 仅做内存回收
sh PrintX.sh report     # 生成最近一次摘要
sh action.sh status     # 查看运行状态
sh action.sh on|off     # 开/关仓库跳转
```

## 注意

- 日志与取证目录只清超过保留天数的文件，目录本身不动。
- `PrintX_AllowAppData` 默认关闭，开启后可能删除应用数据，风险自负。
- `PrintX_KillBg` 默认关闭，开启会无差别清理后台进程。

## 作者

Delete&

## 版本

v1.3.22 / versionCode 46
