<!-- standard-dev-workflow:begin -->
## 标准研发流程

本项目遵循 [研发规范](docs/development/workflow.md) 和项目级 skill `.agents/skills/git-development-workflow/SKILL.md`。

每次更改均须从最新 dev 拉工作分支，PR 回 dev；修复、重构、文档、配置和维护同样遵守，不直接在 dev/main 修改。新模块必须先建真实 GitHub Issue，写清范围与验收，再创建 `feature/<编号>-<slug>`，提交引用 Issue。

环境分支仅 dev/main；发布只允许同仓库 dev → main PR，使用 merge commit。禁止自动合并到 main 或启用其 auto-merge；仅用户明确授权该 main 合并后才执行，CI 通过不构成授权。保留本地 pre-push 保护，禁止直推、强推、删除 dev/main 或绕过 hook/保护。先固定边界/契约，再做纵向切片；按风险完成实际测试与验收，高成本决策记录 ADR。

本地检查入口 `python3 scripts/development/check.py`；安装环境用 `--install`。具体命令维护在 `.development-workflow.json`；空 checks 必须补齐，不能作为通过。演示与生产验收分开；分支就绪不等于部署就绪。

有 Windows EXE 交付目标时按 `docs/development/local-build.md` 接入 winbuild，构建固定提交并留存报告、x64 PE 与制品哈希；本地成功不替代原 Actions 检查、main 合并授权或生产验收。
<!-- standard-dev-workflow:end -->
