# 架构边界

本项目为 **Flowdown**（macOS 原生多线程下载器），完整技术选型见 [Flowdown-Architecture.md](../../Flowdown-Architecture.md)，交互原型见 [Flowdown.html](../../Flowdown.html)。

## 模块与依赖方向

- `UI/`（`Sidebar`、`QueueTable`、`TransferInspector`、`NewDownloadSheet`、`Settings`）：仅订阅 `QueueActor` 发布的快照与触发用户意图，不直接访问 SQLite、进程或网络。
- `Domain/`（`Models`、`QueueActor`、`TransferEvent`）：维护任务状态机、`attemptID` 防串扰、限流快照与持久化协调；通过 `TransferEngine` 协议隔离外部引擎。
- `Engines/`（`TransferEngine`、`Aria2Engine`、`HuggingFaceEngine`）：封装内置签名 `aria2c`（回环 JSON-RPC）与官方 `huggingface_hub` + `hf-xet` 运行时；不自研分段调度引擎。
- YouTube：`MediaExtractor` 调用本机 `yt-dlp` 取得元数据与直链，仍由 `Aria2Engine` 下载，分离流经 `MediaMerger` 调用本机 `ffmpeg` 无损合并；`QueueActor` 负责编排，见 [ADR-0001](../adr/0001-youtube-via-yt-dlp.md)。
- `Infrastructure/`（`JobStore`、`FileVerifier`、`RedactedLog`、`EngineProcess`）：负责 SQLite WAL 持久化、分块 `CryptoKit SHA256` 校验、同卷原子移动、脱敏日志与子进程生命周期。

## 契约与演进边界

- 单体 macOS 桌面应用，无独立后端服务契约；跨进程接口为 `aria2c` JSON-RPC 2.0 与 `HuggingFaceEngine` 逐行 JSON 事件。
- UI 规范以 [Flowdown.html](../../Flowdown.html) 与 [Flowdown-Architecture.md](../../Flowdown-Architecture.md) 第 2 节为准；正式版 `aria2c` 分段视图诚实降级为「已完成 / 待下载」两态。
- 已完成 P1–P3 核心桌面下载闭环、Hugging Face 仓库/分片组/Keychain 凭据适配、磁盘空间预检与恢复以及自包含 `aria2c` 打包；`.github/workflows/development.yml` 的 `quality` 门禁已接入 `macos-latest` 上的 `check.py` + `xcodegen generate` + `xcodebuild test`。
- Windows EXE / `winbuild`：**不适用**（本项目仅面向 macOS 15.0+）。
