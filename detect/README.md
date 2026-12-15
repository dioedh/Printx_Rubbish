# 缓存与空目录清理 检测套件

检测对象：`..\build\`（模块源码）与 `..\dist\Printx_Rubbish-*.zip`（发布包）。

判据真源：GitHub `dioedh/root-module-baseline` 默认分支 `main` 的 `模块基线/tools/check.ps1`。
本地 clone 在 `D:\工作流目录\模块开发基线`，`run.ps1` 默认直接引用该副本（pull 后即最新），
可用 `-CheckPs1` 指向别处。

模块 id 从 `build\module.prop` 动态读取，设备端路径全部按实际 id 拼接，不硬编码。

## 用法

```powershell
# 全量六层
.\run.ps1

# 只跑代码静态（日常复测）
.\run.ps1 -Layer static

# 跑指定几层
.\run.ps1 -Layer base,static,lifecycle

# 指定包
.\run.ps1 -Zip ..\dist\Printx_Rubbish-v1.7.5.zip

# 不碰设备，只做源码与包检查
.\run.ps1 -NoDevice
```

退出码：`0` 无阻断缺陷，`1` 存在 FAIL，`2` 参数错误。

## 七层各测什么

| 层 | 编号 | 内容 |
|---|---|---|
| 1 基线合规 | B01–B13 | module.prop 六字段、id（`-cmatch` 大小写敏感）、version/versionCode、安装器模式、Magisk 版本下限、BOM/CRLF、set_perm 覆盖、`$INFO`、官方 check.ps1 结论、verify.sh、features.md 对账、生命周期打点 |
| 2 代码静态 | S01–S16 | `sh -n` 语法、死函数、配置键三处闭环、未定义变量、死配置键、子命令表、`rm -rf` 归属、安全红线、缓存判定、包内白名单、调试残留、入口契约、日志轮转、shebang |
| 3 行为沙箱 | D01–D08 | status 可执行、配置键数、dry 不真删、坏配置容错、未知命令拒绝、幂等、无残锁、陈旧锁接管 |
| 4 设备运行态 | R01–R10 | 版本一致、modules_update、crond/watch/volkey 单实例、idmap 守卫、配置完整、回收站账实相符、日志上限、status 入口 |
| 5 模块冲突 | C01–C07 | `/data/adb` 清单、其它模块占 cron.d、外部引用本模块路径、运行时目录权限、crond 来源唯一、nat 表占用 |
| 6 装 / 卸链 | L01–L08 | 包与源一致、包内 0755 执行位、设备端权限、待合入版本同源、卸载杀进程顺序、卸载覆盖范围、包内 build-info.txt 一致性、包落 dist 且 sha256 校验 |
| 7 死代码 | T01–T11 | 函数无调用点/重复定义/隐式递归、顶层变量无人读、配置键只写不读或读无默认值、case 不可达分支、已删功能残留字样、空函数、未知脚本入口、shell 反模式 |

## 与骨架规范对齐的几处口径

- `verify.sh` 是新骨架规定必须有、且必须进包的功能验收脚本，**不算**“混入检测脚本”，S11 对其放行；
  `tools\` 目录只在源码侧存在、打包时排除，也不参与 S11。
- `features.md` 与 `README.md` 为 `.md`，按骨架打包规则不进包，L01 对比时从源码侧排除。
- `build-info.txt` 是构建产物，只允许出现在包内，L01 对比时从包侧排除。
- 模块根目录的 `run\` 是生命周期打点目录，打包排除，不进 L01 对比。

## 设计约束

- 所有设备动作**只读**，不改模块、不改其它模块。
- 脚本一律通过 `adb shell su -c 'sh -s'` 走 stdin，**不往手机推文件、不留残留**。
- 沙箱层只在 `/data/media/0/Android/PrintX/_pxtest` 内活动，跑完 `rm -rf`，
  且把 `PmTrim`、内存回收、日志清理、系统垃圾全部关掉，只走 `status`/`dry`，绝不调用 `clean`。
- 不写检测日志文件，结果只在终端输出。

## 新增检查项

层文件里调 `Add-R -Layer <层> -Id <编号> -Name <名称> -Ok <$true/$false> -Detail <说明>`；
需要只是提示不阻断时加 `-Level 'WARN'`（或 `INFO`、`SKIP`）。
