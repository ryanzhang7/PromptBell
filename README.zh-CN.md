# PromptBell

[English README](README.md)

> **原生 macOS SwiftUI 菜单栏 AI 定时唤醒与任务调度器** —— 专为受 **5 小时窗口限额（Usage Limit）** 困扰或需要定时派活的 **Codex、Claude Code、Gemini CLI** 等 AI 开发者打造。**免辅助功能、锁屏照样跑、零第三方依赖。**

---

## 为什么做 PromptBell？

使用 ChatGPT Plus/Pro（Codex）或 Claude Code 跑长任务时，经常在凌晨撞上 5 小时限额被迫中断。现有方案通常有两个硬伤：

1. **模拟点击 / 辅助功能方案**：必须开辅助功能权限、抢前台焦点，**一旦熄屏或锁屏就会失败**。
2. **简单写 `codex exec resume` 脚本**：只要 ChatGPT / Codex 桌面端还开着，就会撞上单写入锁报错（`already has an active writer`）。

**PromptBell** 直接走各家官方非侵入接口 + macOS 原生 `launchd`：

- **免辅助功能、锁屏照常触发 + 未开自动拉起桌面端**：Codex 桌面端未运行时可自动安全清理残留死锁、拉起桌面端等待就绪并深链接激活目标窗口，再走官方 `codex queue --thread <UUID> --message <TEXT>` 实时投递并 8 秒只读复核。
- **纯本地只读额度与用量仪表台（零凭据访问）**：按与官方一致的「剩余可用 %」（100% 绿 → 0% 红）展示 Codex 5h/7d 官方双环遥测，聚合 Claude Code、Gemini CLI 与 Antigravity 公开对话日志的 5h 滚动窗口、缓存命中率与近 7 日活跃趋势；有额度/数据的引擎自动置顶排序。
- **原生 macOS 质感与快捷操作**：融合透明标题栏、弹簧微动效、菜单栏迷你剩余额度条与 Next Up 焦点卡、一键延后（`+15m / +30m / +1h`）、防误触确认、右键菜单与全局快捷键（`⌘N` / `⌘R` / `⌘1–5` / `⌘S`）。
- **多 AI 统一面板**：原生支持 **Codex**、**Claude Code**、**Gemini CLI**，并提供 **Custom CLI** 通用命令模板口（支持 `{prompt_file}` / `{cwd}` / `{session_id}`，轻松接入 OpenCode、Cursor Agent、Kimi、Grok 或任意脚本）。
- **自动识别 5 小时限额重置时间**：毫秒级索引扫描本地日志，在顶部菜单栏与控制台直接提供 **「限额重置 +3 分钟一键定时继续」**。
- **限额未解封自动退避重试**：若服务端实际解封比提示晚 1~2 分钟，自动按 **`+2m → +5m → +10m`** 最多退避重试 3 次。
- **多窗口各自独立长提示词**：单个任务可同时混排多个 AI 窗口，支持并行/串行间隔发送；支持一键套用模板、从 `.md/.txt` 文件导入几千字长任务书（独立文件无损存储，绝不转义损坏）。
- **支持新建定时空白任务**：不仅能续跑已有会话，还能指定项目目录 + AI 引擎，每日/每周定时开新会话做巡检、写日报、跑测试。
- **关闭 App 仍准点触发**：底层全部生成标准 `~/Library/LaunchAgents/io.promptbell.*.plist`，单次任务执行完自动清理；待执行期间自动通过 IOKit `IOPMAssertion` 防止空闲休眠（注意不要合上笔记本盖子）。
- **原生中英双语界面**：自动跟随系统语言，也可在侧边栏一键切换中文 / English。

> **关于 Antigravity**：Antigravity 会话内本身已原生提供 `/schedule` 定时能力，目前没有对外公开的独立外部进程 CLI 用于向已有 GUI 对话注入消息。PromptBell 坚持“不探测未文档化内部服务、不做脆弱 GUI 模拟点击”的工程原则，待官方开放公开 CLI 后将第一时间作为标准 Provider 接入。

---

## 快速安装与构建

### 方式一：下载预编译安装包（推荐，macOS 14+ / Apple Silicon）

前往 [GitHub Releases](https://github.com/ryanzhang7/PromptBell/releases) 下载最新 `PromptBell-*-macOS.dmg` 或 `.zip`，拖入「应用程序」打开即可。

> - **首次打开（未公证本地签名）**：若 macOS Gatekeeper 提示“无法验证开发者”或“已损坏”，请右键 → **打开**，或在终端执行 `xattr -dr com.apple.quarantine /Applications/PromptBell.app`。
> - **芯片架构说明**：Releases 预编译包面向 **Apple Silicon（`arm64`，M1/M2/M3/M4）**；如果你使用的是 **Intel Mac（`x86_64`）**，请使用下方「方式二」从源码一键编译。

### 方式二：源码一键编译打包（零第三方依赖）

需要 macOS 14.0+ 与 Xcode Command Line Tools（Swift 5.9+）：

```zsh
git clone https://github.com/ryanzhang7/PromptBell.git
cd PromptBell
chmod +x build.sh
./build.sh --dmg --zip
open build/PromptBell.app
```

---

## 伴生无界面命令行工具（`promptbell-runner`）

```zsh
RUNNER="/Applications/PromptBell.app/Contents/MacOS/promptbell-runner"

"$RUNNER" preflight   # 检查各 AI Provider 与二进制状态
"$RUNNER" sessions    # 列出 Codex / Claude Code / Gemini CLI 会话
"$RUNNER" limits      # 查看检测到的最新限额重置时间
"$RUNNER" quota       # 读取各 AI 本地额度与近 7 日用量遥测
"$RUNNER" list        # 查看定时任务与最近执行历史
"$RUNNER" migrate     # 从旧版 CodexScheduler 无损迁移任务与登录项
```

---

## 数据与隐私边界

- **只读访问 Agent 数据库**：Codex 数据库严格以 `SQLITE_OPEN_READONLY` 打开，不修改任何内部状态表。
- **完全本地运行**：配置、模板、提示词与日志保存在 `~/Library/Application Support/PromptBell/`，定时项位于 `~/Library/LaunchAgents/io.promptbell.*.plist`，零遥测、零云端上传。
- **合规声明**：本工具仅在合法额度自然重置后帮你自动续跑自己的本地任务，不绕过任何配额或权限限制。

---

## 开源协议

[MIT License](LICENSE)
