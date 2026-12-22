---
name: upstream-sync
description: "Synchronize DSH Lite with an official ccch1mneyyy/dsh-Go upstream release using tooling/lite_sync/ deterministic pruning, conflict handoff, generator rerun, invariant checks, and --no-ff merge. Use when syncing an upstream tag, handling an [Upstream Sync] issue, or classifying a newly introduced upstream module."
---

# 上游同步（DSH Lite ← dsh-Go）

本技能约束维护者或 AI 接手 `[Upstream Sync]` Issue、或手动同步 `ccch1mneyyy/dsh-Go` 新正式版时的标准作业流程。核心原则：**裁剪与不变量校验交给确定性脚本，AI 只做语义判断与冲突消解，且绝不丢失双亲合并历史。**

## 固定六步 SOP

### 1. 永远从确定性脚本起步
先执行确定性预同步脚本，绝不凭印象手动删目录或猜裁剪边界：

```bash
python3 tooling/lite_sync/sync.py run --tag <vX.Y.Z>
```

脚本会读取 `tooling/lite_sync/manifest.json`，拉取目标上游 tag，执行三路合并与确定性裁剪，检查新模块、工作流变更、生成链及不变量，并输出结构化结果。

### 2. 未登记的新模块先请示用户
若脚本报出 `unknown_modules`：
- 先阅读新增模块的源码与入口，用大白话向用户说明该模块的用途、依赖面与保留/裁剪影响。
- 未经用户拍板，不得擅自保留或删除。
- 用户决定后，执行登记命令把裁决固化进 `tooling/lite_sync/manifest.json`：

```bash
python3 tooling/lite_sync/sync.py register --keep <path>
# 或
python3 tooling/lite_sync/sync.py register --prune <path>
```

- 登记完成后，重新执行第 1 步 `sync.py run --tag <vX.Y.Z>`，再继续后续步骤。

### 3. 只解清单列出的语义冲突
只处理脚本报告中列出的冲突与告警，不顺手重构无关代码，并严格遵守 Lite 不变量：
- 保留 Lite 身份：包名 `io.github.vtc88.dsh_lite`、深链 `dshlite://`、应用名 `DSH Lite`。
- 清理指向已裁剪模块的 UI 入口、import、路由与设置索引项，不留死入口。
- 保留 Lite 自有优化与 Android 单端精简边界（具体映射见 `AGENTS.md` 与 `docs/architecture.md`）。
- 若上游升级了 `app/pubspec.yaml` 的 SDK 版本或工具链要求，同步核对 `.github/workflows/ci.yml` 与 `.github/workflows/release-apk.yml` 中的 `FLUTTER_VERSION`、`NODE_VERSION`、`GRADLE_VERSION`。
- 若报出 `workflow_changes`，逐项核对上游工作流变更，确保不恢复多端矩阵、外部自更新或破坏免费云端 CI 约束。

### 4. 按序重跑生成链
严禁手改生成物；只要输入目录有改动，按序重跑对应生成器：

```bash
python3 app/tool/l10n_merge.py
python3 app/tool/guide_sync.py
node sdk/plugin-kit/scripts/sync-skill.mjs
```

### 5. 全量门禁与验证
依次运行以下命令，全部通过后再进入合并收尾：

```bash
python3 tooling/lite_sync/check_invariants.py
python3 tooling/check_docs_hygiene.py
python3 -m unittest discover -s tooling -p 'test_lite_sync.py'
python3 -I runtime/tests/test_patch_dsh.py
(cd app && flutter analyze --no-pub && flutter test --no-pub test/arch/ test/links/ test/settings/index/index_sync_test.dart)
(cd packages/dsh_client && dart test)
(cd packages/dsh_remote && dart test)
```

若涉及真机专属路径（PRoot、无障碍、APK 安装升级等），须如实标注真机验证状态，不得以桌面测试替代。

### 6. 保留双亲合并历史并收尾
- **必须使用 `--no-ff` 完成合并**，严禁 squash merge，否则下次同步的 Git 三路合并基线会丢失。
- 确认 `tooling/lite_sync/state.json` 已更新到本次同步目标 tag。
- 合入 `main` 后，清理临时同步分支（`sync/upstream-vX.Y.Z`）。
- 若仓库存在对应的 `[Upstream Sync]` GitHub Issue，在确认合入与 CI 全绿后附加说明并关闭。
