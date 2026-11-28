# CodeIsland CQ

基于 CodeIsland v1.0.41（`03c77e9`）和本机 CQ Meter。刘海展示 Agent 会话、当前工具、等待审批、完成提示及会话跳转。菜单栏数字依次为 Codex、Claude、Gemini 的 5 小时剩余额度。点击数字查看周额度、重置时间和 Codex 重置卡，也可以手动刷新或调整刷新间隔。

额度由同一个应用包内的 Rust 程序读取。Codex 和 Claude 复用本机登录，Gemini 直接从已登录且运行中的 Antigravity 桌面服务读取 Gemini Models 的共享额度。未返回的窗口显示 `--%`。这个版本不采集 Claude 重置卡，也不会打开额外的 Claude 登录窗口。

## 启动

普通启动会走 CodeIsland 的上游 hooks 安装流程，可在设置的 Hooks 页检查接入状态。Codex 首次需在 `/hooks` 中确认。Antigravity 与 Claude 跟随各自的 CodeIsland 接入方式。

DSH 使用外部 `cdxiaodong/dsh-island` 插件。应将插件配置的 `socketPath` 或 DSH 进程的 `DSH_ISLAND_SOCKET_PATH` 指向 `/tmp/codeisland-$(id -u).sock`，否则当前插件默认使用自己的 socket。DSH 的每轮完成提示取决于插件发送的事件。

## 构建

需要 Apple Silicon、macOS 14 或更新版本、Swift 6 和 Rust。运行 `./scripts/build-cq-edition.sh`，生成 `.build/cq-edition/CodeIsland CQ.app`。本地包使用 ad-hoc 签名，使用独立的 bundle ID，未连接上游自动更新。
