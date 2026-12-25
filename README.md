# 任务感知的延迟关机 · Task-aware Shutdown

[English](README.en.md) · **简体中文**

准备睡觉或休息时，给电脑留一句话：「等现在的任务都忙完，今晚帮我关机。」工具会先等待可观测的工作结束，再经过一段空闲时间和可取消的倒计时，最后请求 Windows 关机。

目前通过 Windows 上的 Codex 技能和事件钩子接收请求、判断任务活动。如果你已经能从手机远程给这台电脑上的 Codex 发指令，也可以躺在床上发出请求。本项目不提供独立远控服务，不能检测任意程序的任务进度。

**关机会影响整台电脑。** 请先保存文件。若有独立下载、渲染、训练或其他未受监控的工作，请勿启用。默认仅在本地时间 00:00 至 07:59 允许关机。

## 安装与试跑

1. 使用 Windows PowerShell 5.1 和支持命令钩子的 Codex。将仓库放入当前用户独占、可写的 ~/.codex/skills/night-shutdown 目录。已有同名安装时先检查，避免覆盖或同时运行两份。
2. 在仓库目录审阅脚本，然后运行下面的模拟。测试只在全新临时目录写入模拟状态，使用 -DryRun -NoWatchdog，不启动守护进程。测试结束可删除输出所指的临时目录。

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\SmokeTest.ps1
~~~

3. 将 [hooks.example.json](hooks.example.json) 中四处示例路径换成实际绝对路径，保留 JSON 双反斜杠。把四个事件的命令合并到 Codex 用户配置目录的 hooks.json，保留已有钩子。仅信任自己审阅过的命令。按客户端要求启用钩子、批准并重新加载。
4. **先不启用关机**。让 Codex 执行一个普通任务，从独立终端用下方 status 检查 ActiveTurnCount 在执行时增加、Stop 后恢复。若事件缺失、计数异常或客户端不支持这些钩子，请勿启用。

## 使用和取消

例如在新任务里明确请求「$night-shutdown，完成并验证本次工作后，等所有 Codex 任务空闲再关机」。技能采用全局模式。仅提到技能名不会自动授权。

在安装目录用独立 PowerShell 查看状态或立即撤销本工具的授权。取消后再查状态，确认 cancelled。若已经向 Windows 提交关机，撤销可能来不及。

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\NightShutdown.ps1 -Action status
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\NightShutdown.ps1 -Action cancel
~~~

## 如何判断结束

- 全局模式（-SessionId '*'）在所有已观测轮次结束、未发现受监控的 Codex 子进程且连续空闲 25 分钟后，才会开始 10 分钟倒计时。仅在本地时间 00:00 至 07:59 且剩余窗口足够时开始。授权在 6 小时后或下一个早上 8 点失效，以较早者为准。
- 控制器也支持指定会话 ID。匹配的 Stop 或 complete 会标记完成，空闲后可直接倒计时。省略 ID 时任意会话都能匹配。未收到完成信号时仍有 25 分钟空闲兜底。Stop 只代表一轮结束，失败、等待确认也可能触发。工具无法判断成果是否正确。
- 守护进程约每 5 秒检查一次，运行中尝试阻止系统自动睡眠。倒计时中新活动会重置计时，检测到键鼠输入会撤销授权。托盘通知可能被隐藏。倒计时由脚本管理，结束时立即请求关机，不强制结束应用。不要依赖系统倒计时或通知来取消。
- 只检测部分 codex.exe 后代进程和已上报的事件。后台服务可能一直阻塞关机，脱离进程树的任务或漏报的活动可能被忽略。状态异常、守护进程退出或系统重启后不保证恢复。检查 WatchdogAlive、DryRun 和本地日志，先撤销旧授权，再决定是否重新启用。不要手改状态文件。

## 禁用与卸载

先取消并确认 WatchdogAlive 为 false，再移除上述四条命令并重新加载 Codex，最后删除本工具目录。state.json、activity.json 和日志可能含会话标识或路径，请勿上传。无需安装系统服务或计划任务。

模拟覆盖控制器入口、提交与停止事件、状态查询及撤销。未验证真实关机、原生通知或不同客户端的钩子兼容性。
