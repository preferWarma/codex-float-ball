# Codex 额度悬浮球

一个不读取 Cookie 或网页的原生 macOS AppKit 应用。默认通过本机 Codex
App Server 获取真实额度；Codex 未安装、未登录或暂时不可用时自动回退到演示数据。

`Sources/CodexQuotaBall/main.swift` 保留首版 Swift UI 实现。由于当前机器的
Swift 编译器与 SDK 补丁版本不匹配，构建脚本使用 `Sources/ObjC/main.m`
作为当前完整实现（真实额度、菜单栏模式及断线恢复均以此文件为准）。

- 外环：每周剩余额度
- 内环：5 小时剩余额度
- 真实数据：`account/rateLimits/read` + `account/rateLimits/updated`
- 真实模式不会回退显示演示额度；连接错误会明确标红，服务未返回的额度窗口显示“暂不可用”
- 自动恢复：每 10 秒轮询、推送更新、子进程断线重连；Codex 尚未启动或安装路径变化时持续重试
- 悬停：独立详情面板水平展开
- 单击：固定/取消固定
- 拖动：移动悬浮球
- 右键：切换真实/演示数据、立即刷新、编辑演示额度、最小化到菜单栏或退出
- 菜单栏模式：5H 可用时显示 `5H xx%`，左键恢复悬浮球
- 5H 窗口未返回时：悬浮球自动显示每周百分比与 `7D`，菜单栏显示 `xx% 7d`

额度查询属于账户状态读取，不会发起模型推理，也不会消耗 Codex Token 或
5 小时/每周使用额度。

协议说明：<https://learn.chatgpt.com/docs/app-server#api-overview-1>

构建：

```bash
./scripts/build_app.sh
```

产物位于 `outputs/Codex 额度悬浮球.app`。
