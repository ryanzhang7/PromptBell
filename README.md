# PromptBell (v0.1 · CodexScheduler)

> 原生 macOS SwiftUI 菜单栏工具：为受 5 小时窗口限制或需要定时派活的 AI 编程助手提供**免辅助功能、锁屏可用、零第三方依赖**的定时唤醒与任务调度。

当前 v0.1 率先完整支持 **ChatGPT / Codex 桌面端 & CLI**（当前打包名 `CodexScheduler.app`），后续将演进为统一支持 **Codex、Claude Code、Antigravity** 等多款 AI 开发工具的开源菜单栏调度器。

当你使用 ChatGPT Plus / Pro 的 Codex 进行长任务开发、半夜撞上 **5 小时额度限制（Usage Limit）** 时，不必定闹钟爬起来手动输入「继续」——也无需开启脆弱的 GUI 模拟点击或保持屏幕常亮。

**CodexScheduler** 基于 Codex 官方内置命令 `codex queue --thread <UUID> --message <TEXT>` 与 macOS 原生 `launchd` 实现：

- **免辅助功能、不抢焦点、锁屏照样跑**：不再模拟鼠标点击或键盘输入，直接通过官方队列投递到桌面端运行中的会话。
- **自动识别 Codex 窗口与加载状态**：只读扫描 `~/.codex/state_5.sqlite` 与 `~/.codex/thread-writer-locks`，直观区分「🟢 桌面端已加载」与「🟡 未加载」。
- **自动解析限额重置时间**：通过索引查询 `~/.codex/logs_2.sqlite` 最新限额日志，在菜单栏和控制台直接提供 **「限额重置 +3 分钟」一键定时「继续」**。
- **多窗口、各自独立长提示词**：单个定时任务可同时指定多个窗口，支持并行或串行间隔发送；既可一键套用「继续」模板，也支持粘贴几千字的多行 Markdown 任务书（独立文件无损存储）。
- **关闭应用仍准点触发**：每个任务对应独立 macOS `launchd` LaunchAgent，单次任务触发完毕后自动清理；配合原生 IOKit `IOPMAssertion` 在待执行期间防止空闲休眠（请勿合盖睡眠）。
- **可选自动兜底**：若到点时 ChatGPT 桌面端已关闭且目标会话未持锁，可自动回退使用 `codex exec resume` 原会话续跑，跑完后自动重开桌面端。
- **纯本地、只读 Codex 数据库**：不修改 Codex 内部 SQLite，不包含任何网络上报或遥测，MIT 开源协议。

---

## 环境要求

- macOS 14.0+（Apple Silicon / Intel）
- 已安装 **ChatGPT / Codex 桌面端**（内置支持 `codex queue` 的新版 `CodexCLI`）或独立 `codex` CLI
- 构建源码需要 Xcode Command Line Tools（Swift 5.9+）

---

## 一键构建与运行

```zsh
git clone https://github.com/ryanzhang7/PromptBell.git
cd PromptBell
chmod +x build.sh
./build.sh
open build/CodexScheduler.app
```

如需安装到「应用程序」目录：

```zsh
cp -R build/CodexScheduler.app /Applications/
open /Applications/CodexScheduler.app
```

> 应用支持在左侧边栏一键开启「登录时常驻菜单栏」。关闭主窗口后应用会安静驻留在顶部菜单栏，有近期任务时会在图标旁显示倒计时。

---

## 命令行无界面工具（伴生执行器）

`.app` 内置独立的无界面 CLI `codex-scheduler-runner`（由 `launchd` 定时唤起，也可手动在终端调用）：

```zsh
RUNNER="build/CodexScheduler.app/Contents/MacOS/codex-scheduler-runner"

# 检查内置 Codex 二进制、数据库与桌面端状态
"$RUNNER" preflight

# 查看所有检测到的 Codex 会话及桌面端加载状态
"$RUNNER" threads

# 查看最近一次限额重置时间与建议续跑时间
"$RUNNER" limit

# 查看已配置的定时任务与最近执行历史
"$RUNNER" list

# 手动立即执行指定任务
"$RUNNER" run <task-uuid> --manual
```

---

## 工作原理与安全边界

1. **会话发现（只读）**：以 `SQLITE_OPEN_READONLY` 读取 `~/.codex/state_5.sqlite` 的顶层交互会话，并通过 `lsof` 检测 `~/.codex/thread-writer-locks/*.lock` 确定哪些窗口当前已被桌面端加载。
2. **限额检测（只读）**：利用 `idx_logs_ts` 索引只读取 `~/.codex/logs_2.sqlite` 最近 24 小时内的 `codex_core::session::turn` 日志，毫秒级解析英文/中文重置时间。
3. **消息投递**：
   - 桌面端运行中 → 调用内置 `codex queue --thread <UUID> --message <TEXT>`，8 秒后只读复查 `queue_1.sqlite` 残留数与 `state_5.sqlite` 更新时间戳确认消费；
   - 桌面端未运行且开启兜底 → 确认无活跃写锁后调用 `codex exec resume` 原会话续跑，结束后按配置重新打开桌面端。
4. **本地数据位置**：任务配置、提示词模板、长提示词文本与运行日志均保存在 `~/Library/Application Support/CodexScheduler/`，卸载时删除该目录及 `~/Library/LaunchAgents/io.codexscheduler.*.plist` 即可完全清理。

> **免责声明**：本工具仅用于在合法额度恢复后自动继续你自己的本地工作流，不绕过任何速率限制、配额或权限控制。

---

## 演进路线（Roadmap）

- [x] **v0.1 — Codex 原生调度闭环**：只读识别桌面端活跃会话与 5 小时限额重置时间、`codex queue` 免锁屏投递、多窗口各自独立长提示词、单次/每日/每周 `launchd` 调度、防空闲休眠与历史日志。
- [ ] **v0.2 — 多 Agent Provider 抽象架构**：
  - 抽象统一的 `AgentProvider` 协议（会话发现、活跃态检查、限额重置时间解析、非侵入消息投递）。
  - 接入 **Claude Code**（会话发现、5 小时窗口重置检测与自动续跑）。
  - 接入 **Antigravity** 及其他支持本地会话恢复或队列投递的 AI 开发工具。
- [ ] **v0.3 — 体验打磨与公开发布**：
  - 统一更名打包为 `PromptBell.app`、设计原生 macOS App 图标与中英双语界面。
  - 增加失败自动重试退避（遇到限额提前触发误差时延迟重试）与更丰富的任务状态监控。
  - 提供 GitHub Actions 自动构建与 `.dmg` / Homebrew Cask 安装支持。

---

## 开源协议

[MIT License](LICENSE)
