# 标准研发流程

## 分支与交付

| 分支 | 用途 | 允许来源 |
| --- | --- | --- |
| dev | 开发/首个集成目标 | 从最新 dev 创建的工作分支 PR |
| main | 生产 | 同仓库 dev 的发布 PR；仅用户明确授权后合并 |

不设置 preview 环境。dev/main 禁止直接 push、强推、删除或绕过保护；Git hook 是本地防误操作，GitHub 保护是服务端门禁，必须分别验证。

每次更改，包括修复、重构、文档、配置和维护，都必须从最新 dev 拉新工作分支；不得在 dev/main 上直接修改或提交。安全保留工作区修改后，例如：

```sh
git fetch origin
git switch -c docs/update-guide origin/dev
```

新模块：真实 Issue（目标、范围、验收、风险）→ 同步 dev → 从 dev 创建 feature/<编号>-<slug> → 实现与测试 → 提交引用 Issue → 工作分支 push → PR 到 dev → 验收。

其他更改同样 PR 回 dev，使用 fix/、docs/、chore/ 等描述性分支；计划性/跨模块变更优先建 Issue。PR 的 Closes 仅在符合 GitHub 默认分支关闭规则时自动关 Issue，完成实际验收后检查其状态。

## main 合并边界

需要发布时准备 dev → main PR，使用 merge commit 保留祖先关系。不得自动合并 main 或启用该 PR 的 auto-merge；CI 通过、dev 已集成或用户要求完成开发均不构成 main 合并授权。只有用户明确授权该 main 合并后才执行，并满足已有审阅/状态要求。不自动删除环境分支，分支合并不等于已部署。

## 实现与质量

高成本决策写 ADR；先定业务边界与接口契约，按完整用户闭环做纵向切片，优先沿用现有模块与工具。跨语言生成类型不得手工改生成物，契约漂移检查加入质量命令。

统一入口：`python3 scripts/development/check.py --install` 安装；`python3 scripts/development/check.py` 验证。命令维护在 `.development-workflow.json`，CI 使用同一入口。空 checks 会失败，必须接入真实检查。

按风险覆盖单元、集成、运行与界面验收；演示/降级通过与真实生产能力分别记录。验收见 acceptance.md；发布与回滚见 release.md。

## 本地 Windows EXE 交付

有 Windows EXE 目标时，按 [本地构建说明](local-build.md)接入 winbuild；其他目标标明不适用。通过项目配置复用统一安装/检查入口、定义实际打包与冒烟，以固定提交构建并归档报告、x64 PE 与制品哈希。本地成功单独记录，不把 Actions 额度不足改写为原检查通过，也不改变 dev/main、推送保护或 main 授权规则。

## 首次落地状态

由初始化 agent 填写：项目范围/首个切片、工具链版本、启动命令、检查命令、dev/main 远端分支/保护证据、CI run/PR、部署平台与未完成项。模板生成不等于这些事项已完成。仅空远端的一次种子引导可在 dev 尚不存在时使用初始化工作分支；之后每次更改均从 dev 拉分支。

已有本地 Git、无 remote 且无 dev 时，先确认已提交种子；仅在 dev 不存在时创建本地 dev 指向该种子，再从 dev 创建工作分支后接入模板，保留原分支、历史和用户修改。无 HEAD 时先完成已授权的流程初始化提交；基线有歧义则确认种子。此过程不创建远端或表示生产就绪，接通远端仍走一次工作分支种子引导。
