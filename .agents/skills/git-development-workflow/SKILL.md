---
name: git-development-workflow
description: 在本仓库开发、修复、修改文档或配置、提交、推送、创建 PR 或发布时，执行从 dev 拉工作分支、Issue 先行、本地推送保护与 main 合并明确授权流程。
---

# 项目研发流程

读取 `docs/development/workflow.md` 与根 AGENTS.md；dev=开发集成、main=生产，不设置 preview 环境。

每次更改均先保留工作区修改，安全同步最新 dev，再从 dev 创建新工作分支；不得直接在 dev/main 上修改或提交。新模块先定义范围与可验证验收，创建当前仓库的真实 Issue，再建 `feature/<Issue 编号>-<slug>`。修复、重构、文档、配置和维护同样从 dev 拉描述性工作分支，如 `fix/`、`docs/`、`chore/`；计划性或跨模块变更优先关联 Issue。

运行实际检查，推工作分支，PR base=dev。完成范围才写 Closes #编号；GitHub 默认分支关闭规则不同，必要时在实际验收后显式关闭 Issue，不能误报已关闭。无 GitHub 权限时可整理需求，不伪造编号或开始模块实现。

需要发布时准备同仓库 dev → main PR，说明检查证据、风险与回滚，使用 merge commit 保留祖先关系。开发完成、dev 已集成、CI 通过或已准备发布 PR 均不构成合并 main 的授权；不自动合并到 main，不启用其 auto-merge。只有用户明确授权该 main 合并后才执行，并仍须满足分支保护。部署另按用户授权和仓库规则执行。

推送前检查当前分支及实际目标；保留按实际远端目标 ref 拦截的本地 pre-push 机制，禁止更新、删除或 force push 到 dev/main，禁止用 --all、--mirror 或 --no-verify 绕过。冲突时保留用户修改，不自动 reset/stash。每个切片完成后执行 `python3 scripts/development/check.py`，空 checks 不是通过。

有 Windows EXE 交付目标时，先读 `docs/development/local-build.md`，用 winbuild 按本项目 SDK/配置构建固定提交并核对报告、PE 与制品哈希。统一安装/检查入口仍是 `.development-workflow.json`；未提交源码不会进入构建。本地通过不代表原 Actions 状态、签名、安装或生产验收通过，不改变 main 合并授权边界。
