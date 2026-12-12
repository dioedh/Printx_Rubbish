# 功能清单

| 功能 | 由谁保证 | 说明 |
|---|---|---|
| 模块文件 | verify | module.prop 可读且 id 为 printx_rubbish |
| 清理脚本 | verify | printx.sh 可执行、语法通过 |
| 配置目录 | verify | /data/media/0/Android/PrintX/清理垃圾 存在 |
| 配置键完整 | verify | 配置文件含不少于 37 个 PrintX_ 键 |
| 回收站路径 | verify | .trash 目录存在，删除可回滚 |
| 定时任务 | verify | cron.d/root 含每小时 clean |
| 状态输出 | verify | state.sh 能输出 VER= 供 WebUI 读取 |
| 安全红线 | verify | resource-cache 硬保护在代码里 |
| 开机拉起 | lifecycle | service.sh 写入 run/svc.start |
