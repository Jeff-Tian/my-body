# Agent Memory（仓库知识沉淀）

此目录存放 AI 编码助手（Copilot / Claude 等）在本仓库工作时沉淀的持久化笔记，
替代原本存放在外部 `~/.agents/memories/repo/` 的内容，便于：

- 团队成员共享同样的"踩坑经验"
- 随 git 历史演进、可 code review
- 克隆仓库即可获得全部上下文，不依赖本地环境

## 文件清单

| 文件 | 主题 |
|---|---|
| [conventions.md](./conventions.md) | 仓库通用约定（Makefile 目标、共享组件等） |
| [fastlane-snapshot.md](./fastlane-snapshot.md) | fastlane snapshot 模拟器 OS 版本不匹配修复 |
| [main-thread-deadlock.md](./main-thread-deadlock.md) | 主线程死锁 / 0x8BADF00D 调试经验（含 .ips 提取方法） |

## 写入规则

- 新增条目请**追加到对应主题文件末尾**，并注明日期。
- 新主题请新建独立 md 文件，并在上方表格登记。
- 只记录**已验证的事实**（崩溃报告、栈、命令输出），不要记录猜测。
- 提交代码时请一并将相关笔记 commit，保持"代码 + 知识"同步演进。
