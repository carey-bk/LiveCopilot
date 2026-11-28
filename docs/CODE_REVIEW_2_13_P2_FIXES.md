# LiveCopilot 2.13 代码审查 P2 修复说明

- **对应计划**：[CODE_REVIEW_2_13_P2_PLAN.md](CODE_REVIEW_2_13_P2_PLAN.md)
- **工作基线**：在包含 P1 7 项修复的工作区之上继续修改（`HEAD = e7dda7a`，已核对 `AppUpdateController.swift` 含 `pendingInstall`）。所有改动保留在工作区，未提交（commit）。
- **本次完成范围**：
  - **第 0 批（测试隔离与清理）**：P2-25 ①②③、P1-14（4 项全部完成）
  - **必修项（11 项全部完成）**：P2-18、P2-7、P2-11、P1-10、P1-11、P2-6、P2-9、P1-9、P2-17、P1-18、P2-2
  - **精选可选项（4 项，在全部必修项通过后完成）**：P2-12、P2-22、P2-20、P1-2（仅三处脚本小修，未改签名方式）
- **改动统计**：含 P1 改动在内共 34 个文件（`+830 / -159` 行），新增 10 条 XCTest 用例（基线 364 → 374，0 失败，26 条跳过，其中新增 3 条为 P2-25 ① 门控的系统钥匙串用例）。
- **合规边界**：未改动回声、Laya 触发、高度动画的阈值与时序；未将密钥、转写、提问或回答原文写入日志、测试或文档；未声称任何未经实测的真机/硬件/屏幕共享结果。

---

## 一、分批验证结果摘要

每批完成后均运行三条命令：
1. `bash StealthApp/scripts/test-core.sh`
2. `bash StealthApp/scripts/test-laya-trigger.sh`
3. `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-p2.noindex test`

| 批次 | 包含项 | `test-core.sh` | `test-laya-trigger.sh` | 完整 `xcodebuild test` | 备注 |
|---|---|---|---|---|---|
| 基线（P1 后） | — | 99 passed | 32 passed | 364 executed, 23 skipped, 0 failed | 日志中存在 `vnode unlinked` |
| 第 0 批 | P2-25 ①②③、P1-14 | 99 passed | 32 passed | **364 executed, 26 skipped, 0 failed** (`TEST SUCCEEDED`) | 新增 3 条系统钥匙串 opt-in 跳过；`vnode unlinked` 归零（0 条） |
| 第 1 批（必修逻辑与诊断） | P2-18、P2-7、P2-11、P1-10、P1-11、P2-6、P2-9 | 99 passed | 32 passed | **369 executed, 26 skipped, 0 failed** (`TEST SUCCEEDED`) | 5 条新单测在修复前定向运行 5/5 失败，修复后全部通过 |
| 第 2 批（必修 UI 与快捷键） | P1-9、P2-17、P1-18、P2-2 | 99 passed | 32 passed | **373 executed, 26 skipped, 0 failed** (`TEST SUCCEEDED`) | P1-9/P1-18/P2-2 3 条单测在修复前定向运行 3/3 失败；修复后连同 P2-17 单测全部通过 |
| 第 3 批（精选可选项） | P2-12、P2-22、P2-20、P1-2（小修） | 99 passed | 32 passed | **374 executed, 26 skipped, 0 failed** (`TEST SUCCEEDED`) | 另加 `bash -n StealthApp/run.sh` 与 `python3 -m py_compile StealthApp/scripts/install-local.py` 通过；`vnode unlinked` 仍为 0 条 |

未做的验证：
- 未进行真机 Sparkle 网络下载、真实多显示器屏幕共享、真机声学录音与真实菜单栏点击验证。

---

## 二、第 0 批：测试环境隔离（4 项）

### P2-25 ① 系统钥匙串用例加 opt-in 门控
- **结论**：确认属实。
- **改动**：`StealthApp/Tests/NativeTests.swift:498`（`testSilentNativeKeychainReadRestoresInteractionPolicy`）、`:1075`（`testKeychainRoundTripInIsolatedItem`）、`:1112`（`testSeparateCredentialDeletionPreservesLiveCredential`）均在开头加入 `try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVECOPILOT_TEST_SYSTEM_KEYCHAIN"] == "1", ...)`。
- **对应测试**：完整 `xcodebuild test` 中跳过数由 23 变为 26，默认测试集不再读写宿主机系统钥匙串。
- **剩余风险**：设置 `LIVECOPILOT_TEST_SYSTEM_KEYCHAIN=1` 仍可按需运行真实钥匙串回归。

### P2-25 ② `AppCoordinator(mock: true)` 注入隔离 `settingsDefaults`
- **结论**：确认属实。`LocalModelManager` 原本硬编码 `UserDefaults.standard`，`LayaRuntimeManager` 和 `AppleSpeechManager` 在 `AppCoordinator.init` 中也未传入 `settingsDefaults`。
- **改动**：
  - `StealthApp/Sources/Stealth/Stores/LocalModelManager.swift:25,40`：将 `verificationDefaults` 改为构造注入属性 `defaults: UserDefaults = .standard`。
  - `StealthApp/Sources/Stealth/Stores/AppCoordinator.swift:166,443-448`：提前构造 `settingsDefaults`，并将其注入 `LocalModelManager`、`LayaRuntimeManager` 和 `AppleSpeechManager`。非 mock 路径仍传入 `.standard`，行为不变。
- **对应测试**：全部 374 条 XCTest 通过，mock 实例不再写 `UserDefaults.standard`。
- **剩余风险**：无。

### P2-25 ③ `LayaCoordinatorTests` 快照 PNG 目录隔离与清理
- **结论**：确认属实。4 处渲染测试默认直接写入 `/tmp/overlay-content-fit-qa`、`/tmp/jev-answer-qa`、`/tmp/jev-settings-qa` 且不清理。
- **改动**：`StealthApp/Tests/LayaCoordinatorTests.swift:417-420,458-462,577-580,601-604`：仅在显式设置 `LIVECOPILOT_SAVE_QA_SNAPSHOTS=1`（或 `JEV_QA_OUTPUT`）时写入固定路径；默认写入唯一临时目录并在 `defer` 中删除。
- **对应测试**：4 条渲染测试仍完整执行所有断言，不再在 `/tmp` 残留文件。
- **剩余风险**：无。

### P1-14（降级）消除 SQLite `vnode unlinked` 告警
- **结论**：确认属实。`IndexingProgressTests` 使用 `defer { Task { await app.shutdown() } }`，临时目录在异步 `shutdown()` 完成前即被删除。
- **改动**：
  - `StealthApp/Sources/Stealth/Knowledge/KnowledgeIndex.swift:49-56`：新增幂等 `func close()` 关闭 `sqlite3` 句柄并清空 `denseCache`，`deinit` 增加 `if let db` 判空。
  - `StealthApp/Sources/Stealth/Stores/AppCoordinator.swift:1599`：`shutdown()` 末尾调用 `await knowledge?.close()`。
  - `StealthApp/Tests/IndexingProgressTests.swift:72,106`：移除异步 `defer { Task { await app.shutdown() } }`，改为在删除 `root` 前显式 `await app.shutdown()`。
- **对应测试**：完整测试日志（`/tmp/lc-p2-batch0.log` 与 `/tmp/lc-p2-batch3.log`）检索 `vnode unlinked` 结果均为 0 条。
- **剩余风险**：若测试体中途抛错提前返回，仍依赖 `KnowledgeIndex.deinit` 关闭句柄；生产路径无影响。

---

## 三、必修项（11 项）

### P2-18 `AppSettings.init(from:)` 遇到未知枚举 rawValue 时整体重置
- **结论**：确认属实。
- **改动**：`StealthApp/Sources/Stealth/Core/Domain.swift:105-160`：保留顶层容器 `try decoder.container(keyedBy:)`，将逐字段解码全部改为 `(try? c.decodeIfPresent(...)) ?? default`。
- **对应测试**：`P2RegressionTests.testAppSettingsUnknownEnumFallsBackWithoutResettingOtherSettings`（`StealthApp/Tests/NativeTests.swift:2677`）。修复前因 `DecodingError.dataCorrupted` 失败，修复后通过。
- **剩余风险**：无（历史页搜索缓存与异步导出留作低优先级未动）。

### P2-7 `SessionStore.saveSnapshotConfirmed` 异步落盘期间删除会话会复活
- **结论**：确认属实。
- **改动**：`StealthApp/Sources/Stealth/Stores/SessionStore.swift:90-137`：
  - `saveSnapshot` 和 `saveSnapshotConfirmed` 入口均检查 `!deletedIDs.contains(id)`。
  - `saveSnapshotConfirmed` 在 `await` 返回后、`applyOutcome` 之前再次检查 `!deletedIDs.contains(record.id)`；若已被删除且 JSON 已落盘，立即执行/入队 `Self.deleteOnDisk` 清理孤立文件并返回 `nil`。
- **对应测试**：`HistoryTests.testDeleteDuringAsyncSaveSnapshotConfirmedDoesNotResurrectOrLeaveFile`（`StealthApp/Tests/HistoryTests.swift:72`）。修复前失败（返回非 nil 且内存中会话复活），修复后通过。
- **剩余风险**：无。

### P2-11 翻译遇到 429 或超时后误写 `completed`，退避后不再补译
- **结论**：确认属实。`timeoutTask` 和 `catch` 之后均无条件写入 `completed[line.id] = line.content`。
- **改动**：`StealthApp/Sources/Stealth/Stores/TranscriptTranslationStore.swift:57,74-77,94,143-216`：
  - 新增 `attempts: [UUID: (content: String, count: Int)]` 与上限 `maxAttemptsPerLine = 3`（含首次共最多 3 次尝试），并在 `refresh()` 与 `stop()` 中同步清理。
  - 仅在翻译成功时写入 `completed[line.id] = line.content` 并清零重试计数；超时或异常时通过 `recordLineAttemptFailure` 累计次数，达到上限后才写入 `completed` 防止永久失败时死循环；熔断（`circuitOpen == true`）时 `pump()` 保持拦截。
- **对应测试**：`HybridLanguageTests.testTranslationRetriesAfterRateLimitBackoffAndCapsRetries`（`StealthApp/Tests/HybridLanguageTests.swift:873`）。修复前失败（仅调用 1 次且未产出译文），修复后通过；原有 `testTranslationCircuitBreakerOnAuthFailureAndRateLimitBackoff` 未改动断言且继续通过。
- **剩余风险**：重试上限设为 3 次，若限流持续超过 3 次退避窗口，该句将停止自动重试（用户仍可在面板手动重新触发）。

### P1-10（降级）`FeedbackView` 按 `items.indices` 绑定存在越界风险
- **结论**：确认属实。`ForEach(items.indices, id: \.self)` 配合 `items![index]` 与下标 `Binding` 在列表刷新时存在 SwiftUI 经典越界风险。
- **改动**：`StealthApp/Sources/Stealth/Support/FeedbackView.swift:159,186-205`：改为 `ForEach(items) { item in itemRow(item) }`，`Toggle` 的 `Binding` 按 `item.id` 查找与回写，移除所有强解包与下标假设。
- **对应测试**：完整构建与 XCTest 通过（SwiftUI 视图层无独立崩溃复现用例）。
- **剩余风险**：极低。

### P1-11（降级）`DiagnosticReport.serviceSettings` 模型名、兼容 host 与脱敏
- **结论**：确认属实。原实现漏掉 Qwen/GLM/Kimi（未用 `settings.analysisModel`），在非 `.compatible` 时仍输出 `compatibleEndpoint` host，且未对模型名做格式/密钥前缀校验。
- **改动**：`StealthApp/Sources/Stealth/Support/DiagnosticReport.swift:112-145`：
  - 新增 `sanitizedModelName(_:)`：校验非空、长度 `<= 100`、仅允许 `[A-Za-z0-9._:/@-]`、拒绝常见密钥前缀（`sk-`、`pk-`、`bearer`、`aiza`、`ghp_`、`gho_`、`xox`、`akia`），不合格时返回 `<redacted>`。
  - `serviceSettings` 改用 `sanitizedModelName(settings.analysisModel)`；仅当 `settings.reasoningService == .compatible` 时输出 `Compatible endpoint host:` 行。
- **对应测试**：`P2RegressionTests.testDiagnosticServiceSettingsUsesAnalysisModelGatesCompatibleHostAndRedactsInvalidModel`（`StealthApp/Tests/NativeTests.swift:2696`）。修复前失败，修复后通过。
- **剩余风险**：无。

### P2-6 诊断白名单 5 处补齐 `livecopilot-laya`
- **结论**：确认属实。5 处均包含 `livecopilot-inference` 但缺少 `livecopilot-laya`。
- **改动**：
  - `StealthApp/Sources/Stealth/Support/DiagnosticReport.swift:10`
  - `StealthApp/Sources/Stealth/Support/DiagnosticBundle.swift:20,39,81,96`
- **对应测试**：`P2RegressionTests.testDiagnosticsAllowlistIncludesLivecopilotLaya`（`StealthApp/Tests/NativeTests.swift:2719`）。覆盖全部 5 条路径（`belongsToApp`、`crashSummary`、`textReportBelongsToApp`、`scan`、`systemReports`），修复前失败，修复后通过。
- **剩余风险**：无。

### P2-9 `LayaWorker.killOwnedProcess` 在 `getpgid` 前检查 `child.isRunning`
- **结论**：确认属实。若子进程已退出且 PID 被复用，原代码仍会调用 `getpgid(pid)` 并向 `-pid` 发送 `SIGKILL`。
- **改动**：`StealthApp/Sources/Stealth/Providers/LayaWorker.swift:270`：改为 `guard let child = process, child.isRunning else { return }`。
- **对应测试**：完整 XCTest 与 `test-laya-trigger.sh`（32/32）通过。
- **剩余风险**：极低（`isRunning` 与 `kill` 之间存在极窄 OS 竞态，已降至最小）。

### P1-9（降级）引导期禁用全局快捷键、本地化冲突提示、默认 ⌃⌥L 冲突时不回填
- **结论**：确认属实。
- **改动**：
  - `StealthApp/Sources/Stealth/Stores/AppCoordinator.swift:737`：`toggleListeningFromShortcut()` 增加 `!onboarding.isPresentingGuide` 守卫。
  - `StealthApp/Sources/Stealth/StealthApp.swift:369`：`toggleOverlay()` 增加 `guard !coordinator.onboarding.isPresentingGuide else { return }`。
  - `StealthApp/Sources/Stealth/Core/Localization.swift:321`：补充 `"A global shortcut is already in use or unavailable. Choose another in Settings → Shortcuts."` 中文翻译。
  - `StealthApp/Sources/Stealth/Hotkeys/HotkeyStore.swift:13-22,102-128`：新增 `HotkeyCombo.unassigned`（`keyCode = UInt32.max`）与 `isAssigned`；初始化时先加载 `toggleOverlay` 与 `combos`，仅在未持久化 `toggleListening` 且默认 `⌃⌥L` 不与已有键位冲突时才回填，冲突时保持 `.unassigned`。
  - `StealthApp/Sources/Stealth/Hotkeys/HotkeyManager.swift:99-105,117`、`StealthApp/Sources/Stealth/StealthApp.swift:87`、`StealthApp/Sources/Stealth/Overlay/OverlayView.swift:352,573`：仅在 `toggleListening.isAssigned` 时注册快捷键及显示快捷键后缀。
- **对应测试**：`P2RegressionTests.testOnboardingBlocksListeningShortcutAndConflictPreventsBackfill`（`StealthApp/Tests/NativeTests.swift:2743`）。修复前 3 处断言全部失败，修复后全部通过；原有 `HotkeyStore` 单测未改断言且全部通过。
- **剩余风险**：`AppDelegate.toggleOverlay()` 需要完整 AppDelegate 生命周期，未单独写 UI 测试，但守卫逻辑与 `toggleListeningFromShortcut()` 一致。

### P2-17 快捷键录制校验、菜单栏无障碍标签本地化、停止中状态文案
- **结论**：确认属实。
- **改动**：
  - `StealthApp/Sources/Stealth/Settings/KeyRecorderView.swift:72-97`：新增 `RecorderButton.functionKeyCodes`（F1–F12）与 `isValidShortcut(keyCode:modifiers:)`，除 F1–F12 外要求至少包含 `⌃`、`⌥`、`⌘` 之一，拒绝纯 `Shift` 或无修饰键组合。
  - `StealthApp/Sources/Stealth/StealthApp.swift:43`：菜单栏无障碍标签改用 `ServiceGuide.text("LiveCopilot, update available", "LiveCopilot，有可用更新", coordinator.settings.language)`。
  - `StealthApp/Sources/Stealth/StealthApp.swift:70`：过渡态按 `coordinator.isRunning` 区分 `Stopping…` / `正在停止…` 与 `Starting…` / `正在启动…`。
- **对应测试**：`P2RegressionTests.testKeyRecorderShortcutValidation`（`StealthApp/Tests/NativeTests.swift:2812`）验证裸键、纯 Shift、Command/Option/Control 及 F5/F12 边界。
- **剩余风险**：菜单栏渲染文案与无障碍标签需在真机 VoiceOver / 菜单栏中目视确认。

### P1-18（降级）左上角缩放角吞掉 Logo 拖拽区左上 14×14
- **结论**：确认属实。`corner = 28`，Logo 位于 `x: 14..42`。
- **改动**：`StealthApp/Sources/Stealth/Overlay/OverlayResizeView.swift:52-57,74-86`：
  - `hitTest` 中，左上角（`edge == [.left, .top]`）保留外圈 12 pt L 形缩放条（`local.x < Self.border || local.y > bounds.maxY - Self.border`），内侧若命中 `OverlayHeaderDragView` 则交还给拖拽视图。
  - `resetCursorRects` 中将左上角光标区域改为对应的外圈 L 形条，避免鼠标悬停 Logo 时误显示斜向缩放光标。
- **对应测试**：`P2RegressionTests.testTopLeftCornerAllowsHeaderDragOverLogo`（`StealthApp/Tests/NativeTests.swift:2769`）。修复前失败，修复后通过。
- **剩余风险**：实际拖拽手感建议在真机悬浮窗目视复核。

### P2-2 右边缘滚动条仅滑块命中时拦截点击 + `apply()` 后补调 `tile()`
- **结论**：确认属实。原 `edgeScroller` 检查 `scroller.bounds`（整条轨道），与代码注释“it keeps its knob; the rest of the edge still resize”矛盾；`OverlayScrollerProbe.Probe.apply()` 修改样式后未调 `tile()`。
- **改动**：
  - `StealthApp/Sources/Stealth/Overlay/OverlayResizeView.swift:58-68`：`edgeScroller` 改为计算 `scroller.convert(scroller.rect(for: .knob), to: root)`，仅当滑块非空且包含点击位置时拦截。
  - `StealthApp/Sources/Stealth/Support/DesignSystem.swift:691-705`：`apply()` 在实际修改 `scrollerStyle` 或 `controlSize` 后调用 `scrollView.tile()`。
- **对应测试**：`P2RegressionTests.testRightEdgeScrollerOnlyInterceptsKnobAndLeavesRestForResize`（`StealthApp/Tests/NativeTests.swift:2784`）。修复前失败，修复后通过。
- **剩余风险**：在极长列表下 overlay 滑块较细短，真机滚动交互建议抽检。

---

## 四、精选可选项（4 项，在必修项全部通过后完成）

### P2-12 `checkForUpdates()` 源探测 `Task` 可在 `cancelDownload()` 中取消
- **入选理由**：与上一轮 P1-3 修改的 `cancelDownload()` 直接相邻，改动极小，补齐探测窗口内用户取消后的残留触发路径。
- **结论**：确认属实。
- **改动**：`StealthApp/Sources/Stealth/Support/AppUpdateController.swift:73,164-174,202`：新增 `probeTask`，在 `checkForUpdates()` 中保存并在 `await refreshSource()` 后检查 `!Task.isCancelled`，在 `cancelDownload()` 中取消并清空。
- **对应测试**：现有 `AppUpdateTests` 与完整 XCTest 全部通过（`refreshSource` 触发真实的 `SPUUpdater` 启动链，未新增 mock updater 测试）。
- **剩余风险**：无。

### P2-22 `DebugLog` 目录/文件显式 `0o700`/`0o600` + 去除日志中 `localizedDescription`
- **入选理由**：直接落实 `CLAUDE.md` 的隐私和日志约束，且 4 处 `DebugLog.log` 位置明确、权限位可单测。
- **结论**：确认属实。
- **改动**：
  - `StealthApp/Sources/Stealth/Support/DebugLog.swift:9-10,45`：创建日志目录设 `0o700`，创建日志文件设 `0o600`。
  - `StealthApp/Sources/Stealth/Stores/SessionStore.swift:76,305`、`StealthApp/Sources/Stealth/Audio/MicCaptureManager.swift:301`、`StealthApp/Sources/Stealth/Audio/AudioCaptureManager.swift:222`：将 `error.localizedDescription` 改为 `err=\((error as NSError).domain):\((error as NSError).code)`。
- **对应测试**：`P2RegressionTests.testDebugLogCreatesFileWithOwnerOnlyPermissions`（`StealthApp/Tests/NativeTests.swift:2823`）验证新日志文件权限为 `0o600`。
- **剩余风险**：已存在的旧日志文件权限不会在仅追加时修改，需轮转或新建时生效。

### P2-20 模糊编码提示改引导另存为 UTF-8 + PDF 逐页 `autoreleasepool`
- **入选理由**：避免误导用户寻找不存在的编码选择 UI，且为大 PDF 解析增加零风险的内存峰值保护。
- **结论**：确认属实。
- **改动**：
  - `StealthApp/Sources/Stealth/Knowledge/DocumentParser.swift:38,332`：更新 `ambiguousEncodingMessage` 文案；PDF 逐页提取包裹 `autoreleasepool`。
  - `StealthApp/Sources/Stealth/Core/Localization.swift:441`：同步更新对应中英文键。
- **对应测试**：`IndexingProgressTests`（含编码歧义与 PDF 解析相关测试）全部通过。
- **剩余风险**：无。

### P1-2（降级，仅三处脚本小修，未动签名策略）
- **入选理由**：按计划明确允许的三处低风险脚本防错修复，避免 CRLF 签名标识、异常 `OLD_BUILD` 和 LaunchServices 注册残留。
- **结论**：确认属实。
- **改动**：
  - `StealthApp/run.sh:16`：读取 `.signing/identity` 时去除 `\r` 和首尾空白。
  - `StealthApp/run.sh:29`：校验 `OLD_BUILD` 匹配 `^[0-9]+(\.[0-9]+)*$`。
  - `StealthApp/run.sh:48-49`、`StealthApp/scripts/install-local.py:113`：补齐 `DerivedData.noindex/Build/Products/Release/LiveCopilot.app` 的 `lsregister -u` 清理。
- **对应测试**：`bash -n StealthApp/run.sh` 与 `python3 -m py_compile StealthApp/scripts/install-local.py` 均退出 0。
- **剩余风险**：未在真机执行完整 `run.sh` 安装流程，签名方式与原有逻辑完全一致。

---

## 五、本轮跳过的项与原因

### 1. 本轮明确禁止修改的项（严格未触碰）
| 项 | 原因 |
|---|---|
| **P2-1** `layoutSubtreeIfNeeded` 布局重入告警 | 按用户要求本轮不改（涉及悬浮窗高度缓动与布局时序）。 |
| **P2-3** Live `delegation_id` 处理 | 按用户要求本轮不改（需 opt-in 真实集成验证）。 |
| **P2-4** `_dyld_get_image_*` / `dladdr` | 按用户要求本轮不改。 |
| **P2-10** `LayaTriggerController.setSpeaking` | 按用户要求本轮不改（涉及 Laya 触发时序）。 |
| **P2-13（SecItem 移线程部分）** | 按用户要求本轮不改（涉及钥匙串弹窗线程风险）。 |
| **P2-14** 悬浮窗 `maxSize` 固定 700×1000 | 按用户要求本轮不改。 |
| **P2-15** 屏幕参数变化清空 `targetScreen` | 按用户要求本轮不改（需多显示器真机验证）。 |
| **P2-16** 防捕获子窗口 frame 检测 | 按用户要求本轮不改（需真机屏幕共享验证）。 |
| **P2-23** `ServiceEndpoint.make` base 路径规范化 | 按用户要求本轮不改（可能影响已有钥匙串账户键）。 |
| **P1-5** Laya 冷加载期间开场首题补评 | 按用户要求本轮不改（需产品/设计决策）。 |
| **P1-12 第 1 点** 本地向量自动迁移 OpenAI 索引 | 按用户要求本轮不改（属产品决策）。 |
| **P1-13** Popover 伸出窗外时贴边收起 | 按用户要求本轮不改（需真机复现）。 |
| **P1-16** 外放模式短确认词回声阈值 | 按用户要求本轮不改（禁止无录音证据调声学阈值）。 |
| **P1-2（签名方式）** | 按用户要求本轮不改（未改成 `--options runtime` 重签）。 |

### 2. 其他未纳入本轮的可选项（延后处理）
| 项 | 原因 |
|---|---|
| **P2-25 ④** Swift 6 告警清理与 `test-core.sh` `-target` | 非功能缺陷，且部分为 macOS 27 SDK 新弃用告警（如 `loadItem`），留待后续专门清理。 |
| **P2-25 ⑤** 9901e70 其余 UI 单测缺口 | 已为本轮触及的 P1-18、P2-2、P2-17、P1-9 补齐核心单测，其余视觉交互单测可随 UI 专项补充。 |
| **P2-8** 自动题 `conversation.begin` 入队/出队时机 | 调整去重时机影响排队期间同题重复到达行为，风险高于本轮收益，延后单独验证。 |
| **P2-13（前两点）** `refreshKeyState` 交互授权与 `.live` 保存复核 | 涉及钥匙串状态机与弹窗路径，留待可真机验证 Keychain 交互时一并处理。 |
| **P2-19** Chat Completions `[DONE]` 与 1 MB SSE 上限 | 问题存在：`ChatCompletionsProvider.swift` 收到 `"[DONE]"` 时会直接把 `completed` 设为 `true`，未收到 `finish_reason` 但已有部分正文的流会被当成成功完成（`completed && hadText` 防不住提前到达的 `[DONE]`）。本轮不修的原因是部分兼容网关从不发送 `finish_reason`，改严格后这些网关会全部报错，需要单独设计兼容策略。 |
| **P1-6（降级）** `LayaWorker.perform` 错误分类 | P1 复核已确认原三个触发路径不成立或极难触发，优先保持 Laya 运行时稳定。 |
| **P2-24** 模型下载超 `knownByteCount` 提前取消 | 需构造大流量流式下载桩验证，留待后续网络加固批次。 |
| **P2-5** `AnswerCleanup` 边角规则 | 涉及流式答案清洗输出，留待独立补全完整流式样本单测后再改。 |
| **P2-21** Live `onCancel` 守卫与非证据小节标题渲染 | 分别与 P2-3 和 UI 视觉规范相关，本轮保持不动。 |
| **P2-18（剩余）** 历史页搜索缓存与异步导出 | 低优先级体验优化，计划已标明后置。 |
| **P1-12 第 2、3 点** 复用本地推理进程与迁移进度计数 | 与第 1 点产品决策耦合，留待第 1 点拍板后一并处理。 |

---

## 六、遗留修正

本节记录对上一轮 P2 交付中 3 处遗留问题的修正（严格未改动 P1 代码逻辑及 `AppUpdateController.swift` 中 P1-3 的 mirror retry / `pendingInstall` / `awaitingMirrorAbort` 状态机与注释）。

### 1. P2-12 补全（`AppUpdateController.swift`）
- **改动**：
  - `StealthApp/Sources/Stealth/Support/AppUpdateController.swift:74`：将 `manualCheck` 改为 `private(set) var manualCheck = false`，便于单测断言。
  - `StealthApp/Sources/Stealth/Support/AppUpdateController.swift:161-183`：从 `checkForUpdates()` 的 `probeTask` 中抽取 `completeSourceProbe(cancelled:startUpdater:)`；在 `await refreshSource()` 返回且 `!Task.isCancelled` 后，额外检查 `blockingReason() == nil`。若探测期间出现阻塞活动（监听、索引或模型准备），则不调用 `updater?.checkForUpdates()`，改为清空 `manualCheck = false` 并调用 `fail("请先结束监听、索引或模型准备，再检查更新。")`（进入 `.failed` 并清空 `requestedInstall`，与 P1-3 保持一致，避免菜单栏等待状态未关闭而在后续后台检查时误弹“已是最新”）。
  - `StealthApp/Sources/Stealth/Support/AppUpdateController.swift:212-219`：`cancelDownload()` 中同步重置 `manualCheck = false`。
- **测试**：
  - 新增 `AppUpdateTests.testSourceProbeBlockedOrCancelledResetsStateWithoutStartingUpdater`（`StealthApp/Tests/AppUpdateTests.swift:251`），覆盖：阻塞时进入 `.failed` 并设置阻塞提示且不触发 updater、已取消时不触发 updater、未阻塞时正常触发 updater、以及 `cancelDownload()` 重置 `manualCheck`。
  - 注：`checkForUpdates()` 内部调用 `refreshSource()` 并驱动真实的 `SPUUpdater`，因此直接通过提取出的 `completeSourceProbe(cancelled:startUpdater:)` 对探测返回后的状态转移做确定性单测；未覆盖真实网络探测与 `SPUUpdater` 联动。

### 2. P2-17 修正（`KeyRecorderView.swift`）
- **改动**：
  - `StealthApp/Sources/Stealth/Settings/KeyRecorderView.swift:72-75`：撤销对 F1–F12 无修饰键的放宽，移除 `functionKeyCodes` 例外；`RecorderButton.isValidShortcut(keyCode:modifiers:)` 统一要求所有全局快捷键（含 F1–F12）至少包含 `⌃`、`⌥`、`⌘` 之一。
- **测试**：
  - 更新 `P2RegressionTests.testKeyRecorderShortcutValidation`（`StealthApp/Tests/NativeTests.swift:2813`）：单按 `F5`、单按 `F12`、`⇧F12` 均断言为非法（修复前定向运行 3 处断言失败），`⌥F5` 断言为合法，修复后通过。

### 3. P2-19 文档更正（仅改文档，未改代码）
- **改动**：已更正本文第五节第 2 表中 P2-19 的跳过理由：确认问题存在（`ChatCompletionsProvider.swift` 收到 `"[DONE]"` 时直接置 `completed = true`，`completed && hadText` 防不住提前到达的 `[DONE]`），本轮不修是因为部分兼容网关从不发送 `finish_reason`，改严格会导致这些网关报错，需单独设计兼容策略。

### 验证输出摘要
| 命令 | 结果 |
|---|---|
| `bash StealthApp/scripts/test-core.sh` | **99 deterministic checks passed** |
| `bash StealthApp/scripts/test-laya-trigger.sh` | **32 Laya trigger regression checks passed** |
| `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-p2.noindex test` | **375 executed, 26 skipped, 0 failed**（`** TEST SUCCEEDED **`，日志中 0 条 `vnode unlinked`） |

