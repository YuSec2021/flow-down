# 本地 Windows EXE 构建与交付

仅 Windows EXE 目标适用；其他目标标记不适用。本文件是接入清单，不表示已安装工具、配置项目或构建成功。

## 接入

1. 检查现有 `winbuild` 或 `~/.local/bin/winbuild`。缺失时由 standard-dev-workflow skill 随附的 `scripts/winbuild/pipeline.py install` 安装控制端；复用兼容版本，避免覆盖已升级工具。
2. 在 Mac 使用支持 prlctl 的 PD，来宾 Windows 11 ARM64 需有 Parallels Tools、当前用户会话和可读写的 Mac Downloads 共享。已有健康 SDK 先 doctor，首次缺失时 setup，再 doctor。
3. 在从最新 dev 创建的工作分支中，按实际清单、锁文件、源码入口和打包脚本接入 `.windows-build.json`。安装/质量步骤复用 `.development-workflow.json` 的统一入口，打包和冒烟按本项目定义。没有 EXE 目标时不生成此配置。
4. 提交本次范围内的源码及配置，固定 SHA 后构建。不要提交无关修改；未提交源码不会进入快照。

```sh
~/.local/bin/winbuild doctor --vm 'Windows 11'
# 首次缺少 SDK 时：~/.local/bin/winbuild setup --vm 'Windows 11'
~/.local/bin/winbuild build --project /absolute/project --ref <完整提交SHA> --vm 'Windows 11'
```

配置 version=1、target_arch=x64；声明 name、有序 steps（name/argv/超时）、artifacts、executables。输入预取 downloads 可声明 HTTPS URL、文件名和 SHA256，在 `{inputs}` 消费；不得提交凭据。支持 `{python}`、`{uv}`、`{node}`、`{npm}`、`{git}`、`{iscc}`、`{source}`、`{run}`。其他框架需配置各自 SDK 与 Windows x64 打包命令，不能把任意源码自动变成 EXE。

默认配置来自该提交，`--config` 仅覆盖配置、不会纳入未提交源码。源码通过 git archive 传入，符号链接/子模块/LFS 需另行明确处理。构建在来宾新目录执行，一台 VM 一次一个任务；用户主目录共享只用于传输，不是恶意代码沙箱。

## 验收与边界

默认输出：`~/Builds/windows/<name>/<run-id>/`，包含 report.json、logs、artifacts。要求 CLI exit 0、报告 success、提交/配置/构建器哈希正确、主 EXE 为 AMD64 PE、制品回传 SHA256 一致，并实际完成该应用的最小冒烟。目录版携带全部依赖，合法空元数据保留；独立的 EXE/ZIP/安装包不得为空。失败、超时和缺失制品都保留失败证据。

Python 冻结程序应验证中文 help 等非 ASCII 输出；PyInstaller 可用运行时 `X utf8` 固定编码。PowerShell 5.1 打包脚本逐条检查原生命令退出码。Inno 翻译与输入/输出目录按真实路径验证。

Windows ARM64 使用 x64 工具链生成 x64 主程序；仿真通过不代表真实 x64 游戏/GPU/驱动/输入验收通过。构建、签名、安装、分发和生产部署分别记录。

本地报告不冒充原 Actions 检查通过，不绕过保护。上传 Release、安装候选软件和发布另按授权执行；main 合并仍须用户明确授权，不启用 auto-merge。

接入后补充：本项目实际配置/SDK版本、启动与打包命令、健康检查、报告位置、制品与回滚方式。保留已有项目更严格规定。
