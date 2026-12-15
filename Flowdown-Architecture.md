# Flowdown ｜ macOS 多线程下载器技术选型

首版面向经常下载模型权重、开发工具和大型素材的 Mac 用户。产品目标是让用户知道下载是否还在推进、哪里变慢、断网后能否接着下，以及文件何时可以安全使用。工程策略为**极度克制自研、最大化复用现成成熟模块**。示例任务使用 AtomicChat v6 两个 GGUF 分片和 Repair LoRA，共 43,656,594,208 字节。原型中的速度、剩余时间和三态分段图均为模拟值。

## 1. 推荐决策

| 层次 | 首版选择 | 取舍与验证 |
|---|---|---|
| 客户端 | Swift 6、SwiftUI、少量 AppKit，使用 macOS 27 SDK，建议最低 macOS 26 | 使用 NavigationSplitView、toolbar、Table、Inspector、Settings、MenuBarExtra。系统提供材质、快捷键和辅助功能。26 上回退到该系统的默认样式，发布前用两代系统真机验证。 |
| 任务控制 | Swift Concurrency，QueueActor 串行处理状态，MainActor 发布快照 | 进度每秒刷新 2–4 次，避免每个网络数据包触发界面重绘。每个任务尝试有唯一 attemptID，丢弃上次尝试迟到的事件。 |
| HTTP 引擎 | 随 `.app` 内置静态编译并签名的 `aria2c`（`Contents/Helpers/aria2c`），通过回环 JSON-RPC 控制 | 分段、续传、重试、限速全由成熟引擎现成承担，App 仅编写薄层 RPC 胶水，**不自研分段调度算法**。用户开箱即用，无需本机安装 Homebrew 依赖。 |
| 模型仓库 | 复用官方 `huggingface_hub` + `hf-xet`（固定版本） | 输入 repo、revision 和文件名。把可变修订解析为提交并记录，按提交取文件。直接复用官方传输与 Xet 自适应并发能力，不重写协议栈；无法取得细粒度区块时仅显示文件级/阶段进度。 |
| 持久化 | SQLite + GRDB，WAL 模式 | 任务、文件、重试时间、校验结果持久化。`aria2` 的 `.aria2` 控制文件和 HF 下载缓存保留原位。凭据存 Keychain，数据库保存凭据引用。 |
| 校验与交付 | CryptoKit SHA256 分块读取，同卷临时目录 | 全文件顺序校验，避免一次载入数十 GB。目标存在时请求选择保留两份或替换。校验成功后原子移动，同卷移动避免第二次完整拷贝。 |
| 分发 | Developer ID 签名、公证、直接分发（不上 Mac App Store） | 随包内置的 `aria2c`（确保无外部 Homebrew 动态库依赖）及模型运行时统一使用相同 Developer ID + Hardened Runtime 签名公证；在「关于/开源许可」中提供 `aria2`（GPL-2.0-or-later）对应版本的源码声明。 |

### 引擎候选

| 方案 | 适用范围 | 成本与限制 | 采用结论 |
|---|---|---|---|
| 内置 `aria2c` 子进程 | HTTP、HTTPS 大文件 | 仅限官网直接分发（受沙盒限制不上 MAS）；需随包处理 GPL-2.0 声明；RPC 仅提供 `bitfield` 而非活跃分段区间 | **首版及正式版默认 HTTP 引擎**（自研成本最低） |
| `huggingface_hub` + `hf-xet` | Hugging Face 模型仓库 | 需打包或调用独立精简运行时，须做好所有动态库的签名公证 | **模型仓库默认引擎** |
| 自研分段（`libcurl` / `URLSession`） | 需要三态活跃分段图或上架 MAS | 需自行维护 Range 探测、分块调度、`pwrite` 落盘、断点位图与重试状态机 | **暂不立项**，仅当未来明确需要 MAS 上架或引擎替换时再评估 |

## 2. 界面与业务约束

统一工具栏放新建下载、全部暂停、搜索和详情。侧栏延伸到窗口边缘，彩色符号按状态及类型筛选。列表显示名称、来源、总大小、进度、速度与行操作，选中任务后下方展开速度、分段、信息。长文件名正式版采用中间省略，始终保留分片编号和扩展名。系统开启降低透明度、增加对比度时采用系统提供的替代材质，状态同时用文字和图标表达。

- 新建支持 HTTPS 直链和 Hugging Face 文件页面。对后者先读取仓库信息，展示提交、文件清单、大小和本地路径。允许用户选择同组分片，下载内容以确认的清单为准。
- HTTP 任务可设置最大并发请求数（对应 `aria2` 的 `-s`/`-x`），Xet 任务展示自动或高性能。首版总限速通过 `aria2.changeGlobalOption` 作用于 HTTP 任务，混合队列须注明覆盖范围。原型简化为统一限速模拟。
- 速度图以单调时钟计算 60 秒有效字节增量，暂停、重试和恢复清空瞬时速度。任务未提供总大小时展示已收字节，不显示推测百分比。
- **分段视图诚实降级**：受限于 `aria2` RPC 只提供已完成块位图（`bitfield`），正式版 256 格分段图只展示**「已完成 / 待下载」两态**，并在上方单独展示当前连接数（不从连接数推算或伪造「传输中」活跃块位置；原型中的三态仅作交互演示）。
- 关闭主窗口后菜单栏保留任务，退出应用时先让引擎落盘。休眠唤醒后核对版本并继续。首版无需常驻系统服务。
- 常用快捷键建议为 ⌘N 新建、⌘F 搜索、空格暂停或恢复、⌘I 查看详情。原型支持空格与桌面搜索快捷键，其他为正式版规格。

## 3. 模块和数据流

    FlowdownApp/
      UI/              Sidebar、QueueTable、TransferInspector、NewDownloadSheet
      Domain/          DownloadJob、Artifact、QueueActor、TransferEvent
      Engines/         TransferEngine、Aria2Engine、HuggingFaceEngine
      Infrastructure/  JobStore、CredentialStore、FileVerifier、EngineProcess
      Diagnostics/     MetricsSampler、RedactedLog、BenchmarkRunner

TransferEngine 暴露 capabilities（含 `supportsActiveSegmentRanges`、`supportsGlobalSpeedLimit`）、prepare、start、pause、resume、cancel、snapshot 和事件流。事件带 jobID、attemptID、时间、已完成字节、可选总长度及可选分段位图。引擎能力决定界面可用控件。取消任务默认保留已下载部分，删除文件是独立操作。

| 记录 | 必要字段 |
|---|---|
| Job | id、engine、state、sourceIdentity、destinationBookmark、priority、attemptID、retryAt、lastError |
| Artifact | jobID、relativePath、expectedBytes、expectedSHA256、strongETag、revisionCommit、stagingPath、verifiedAt |
| EngineState | jobID、engineTaskID、resumeMetadataPath、lastDurableBytes、updatedAt |

状态从排队、探测、下载、校验进入完成。下载可以转入暂停、等待重试、等待授权或磁盘空间不足。应用重启先对照引擎控制文件（`.aria2` / HF 缓存）和实际文件。仅凭文件长度不能认定完成，尤其是预分配文件。多分片任务全部通过校验后才发布整组完成事件。

### 现成引擎接入细节

1. 由 `Foundation.Process` 启动应用 Bundle 内置的 `Contents/Helpers/aria2c`（构建时通过 `otool -L` 校验无外部动态库依赖）。使用独立配置和同卷临时下载目录，RPC 仅监听回环，每次启动生成随机端口与密钥，通过权限受限（`0600`）的配置传递。退出时请求 `aria2.shutdown` 优雅落盘并核对进程退出。避免把签名 URL 和令牌打印到日志。
2. 通过 `aria2.addUri`、`tellStatus`、`pause`、`unpause`、`remove`、`changeGlobalOption` 控制任务，保存 GID 映射。通过 `completedLength`、`totalLength`、`downloadSpeed`、`connections` 和 `bitfield` 获取进度并驱动两态分段图。
3. 模型适配器通过独立精简运行时和薄封装调用官方 `huggingface_hub`（`hf_hub_download`）与 `hf-xet`，向标准输出写逐行 JSON 事件；诊断输出单独读取，保持两个管道畅通。取消后保留同一缓存目录，恢复时再次提交相同任务以复用缓存。
4. 模型仓库记录稳定的原始来源，签名重定向过期后重新解析。跨域跳转时移除原站认证头。文件名去除路径穿越和目录分隔符，确保实际写入仍位于用户选择的目录内。

## 4. 用 Qwen4 验证引擎参数与提速效果

本节用于确定内置 `aria2c` 与 `Xet` 的默认并发参数，不涉及自研调度算法。选择同一提交的 28,292,243,744 字节第一片，保持网络、代理策略、目标磁盘一致。每轮仅运行一个下载器，使用独立空目录排除本地热缓存。先做 60 秒短测，再对最佳两种方法完整下载。记录总流量，避免不必要地重复下载模型。

| 组别 | 变量 | 记录结果 |
|---|---|---|
| 浏览器 | 默认下载 | 首字节时间、有效 MB/s、实际 CDN 主机 |
| `aria2c` | `-s` 与 `-x` 同步设为 1、2、4、8，`-k 16M` | 稳态吞吐、重试率、尾部耗时、实际连接数 |
| `Xet` | 默认、自适应高性能模式 | 完成时间、CPU、磁盘写入量、缓存命中情况 |

每个短测重复三轮并交错顺序。有效吞吐按唯一完成字节除以墙钟时间计算，另记含校验的总耗时。若 4 路已接近 8 路，选择资源占用较低的 4 路作为默认值。若各组都慢，先排查实际 CDN 域名、代理出口、丢包和磁盘。当前没有真实网络测速结果。

## 5. 研发顺序和验收

| 阶段 | 交付 | 通过条件 |
|---|---|---|
| P0 · 参数验证 | `aria2c` 与 `Xet` 命令行试验 | 测出本机并发收益与最优 `-s`/`-x`/`-k` 默认参数；确认目标模型的三个 SHA-256 |
| P1 · 桌面闭环 | 内置签名 `aria2c`、队列、新建、暂停恢复、目录选择、两态分段图、GRDB 持久化与 SHA256 校验 | 断网、退出、强制终止后可按 `.aria2` 恢复，文件与源哈希一致；不覆盖同名文件 |
| P2 · 模型仓库 | `huggingface_hub` + `hf-xet` 适配器、版本固定、分片组、令牌、自动续传和校验 | 一个分片失败只重试该片，过期链接可刷新，三文件均通过后才显示可用 |
| P3 · 发布验证 | 菜单栏、深色模式、键盘操作、内置二进制签名与公证、GPL 开源声明 | 全新 Mac 下载即用（零外部依赖），日志无敏感链接，磁盘不足可恢复 |

## 一手资料

- [Apple · Modernize your AppKit app, WWDC26](https://developer.apple.com/videos/play/wwdc2026/289/) 与 [Platforms State of the Union](https://developer.apple.com/videos/play/wwdc2026/102/)
- [aria2 · 分段参数和 RPC 手册](https://github.com/aria2/aria2/blob/master/doc/manual-src/en/aria2c.rst) 与 [Homebrew 软件包信息](https://formulae.brew.sh/formula/aria2)
- [Hugging Face · Xet 并发与高性能模式](https://huggingface.co/docs/huggingface_hub/main/en/package_reference/environment_variables) 与 [Qwen4 v6 文件清单](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/tree/v6)
