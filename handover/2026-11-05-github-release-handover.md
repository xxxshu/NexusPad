# NexusPad GitHub 仓库与版本发布交接

## 目标

按用户指定范围更新 NexusPad GitHub 仓库、README.md，并在 GitHub Releases 发布最新桌面端和手机端安装包。

## 已完阶段

- Android 11 手柄兼容性修复已完成；用户确认手柄可用，LAN/USB/蓝牙后台测试均未主动断开。
- Android 16 的 USB 连接问题已由用户确认恢复；Android 16 USB 后台保持尚未测试。
- Android 16 LAN 后台数秒后主动断连的问题已记录在 `device-issues/android-background-disconnect.md`，并按用户要求暂时搁置，未确认系统归因。
- 工作区已有历史版本目录 `releases/0.9.6/`，其中包含桌面安装包和 Android APK；是否为本次准备发布的最新产物仍需核验。
- 本次 GitHub 推送、README 更新和 Releases 上传均尚未开始。

## 当前进度

- 本次交接目标整体进度：0%。
- GitHub 仓库无本次已完成的 push。
- README.md 和安装包发布尚未处理。
- 工作区有大量既有未提交修改、删除项和未跟踪文件；尚未暂存或提交。

## 活跃模块

- Git 工作区与远程 GitHub 仓库的推送范围。
- `README.md`。
- `releases/0.9.6/` 及桌面端、手机端最新构建产物。
- GitHub [Releases](https://github.com/xxxshu/NexusPad/releases)。

## 后续计划

1. 更新项目的 GitHub 仓库（push 范围不包括 `handover`、`memory`、`plan`、`putOff`、`AGENTS.md`、`memory-Index.md`）。
2. 更新 `README.md`。
3. 在 [Releases](https://github.com/xxxshu/NexusPad/releases) 中更新最新桌面端以及手机端安装包。

## 风险预警

- 当前工作区包含大量修改、删除及未跟踪文件，且这些变更属于既有工作内容；后续必须逐项审查 push 范围，不能用全量暂存把排除项或无关内容带入提交。
- `releases/0.9.6/` 和构建目录中的安装包存在，但其版本、时间戳及内容是否对应最终准备发布的代码尚未核验；发布前需要确认桌面端与手机端产物匹配。
- Android 16 LAN 后台断连仍未修复，原因未证实；Android 16 USB 后台保持尚未测试。不要在 README 或 Release 文案中宣称后台保持已解决。
- 本交接未执行任何远程仓库写入或 Release 发布。

## 执行规范

遵循 `AGENTS.md` 第 1 节执行规范，不在此重复。

## 搁置项

- `putOff/android-background-disconnect.md`：Android 16 LAN 后台数秒后主动断连，原因未证实，用户要求暂缓调查；详见 `device-issues/android-background-disconnect.md`。
