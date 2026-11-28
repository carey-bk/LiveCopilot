# LiveCopilot 2.13 P2 修复计划（交给 Gemini 执行）

- **来源**：Gemini《2.13 全仓深度代码审查报告》里的 P2-1 到 P2-25，加上复核后从 P1 降下来的 9 项（P1-2、5、6、9、10、11、12、14、18）。复核理由见 [CODE_REVIEW_2_13_P1_FIXES.md](CODE_REVIEW_2_13_P1_FIXES.md) 第三节。
- **范围约束**：遵守 `CLAUDE.md`。不要把密钥、转写、提问或回答原文、私有文档写进日志、测试快照或 Git。真实 API、真机和屏幕共享相关的结论，没有证据就不能声称已验证。
- **本计划的复核深度**：Claude 只核实了下列各项，其余条目都只是报告里的说法，**动手前必须先读源码确认**。
  - 已按代码确认属实：P2-6、7、8、9、11、17、18、19
  - 属实但风险很低：P2-4、P2-23
  - 与代码自身注释矛盾、可以确认：P2-2

---

## 〇、开工前提

1. **先提交 P1 修复，再开 P2 会话。** 7 项 P1 修复目前还没提交，而 P2 会改到同一批文件：`AppCoordinator.swift`、`AppUpdateController.swift`（P2-12 正好落在 P1-3 改过的 `checkForUpdates`/`cancelDownload` 附近）、`KnowledgeIndex.swift`、`TranscriptStore.swift`。P2 会话应从包含 P1 修复的提交开始，否则会冲突，或者把 P1 修复冲掉。
2. **每一项都按同样的流程做：**
   1. 读源码，确认问题存在；
   2. 写一个在修复前会失败的测试，能写就写；
   3. 做最小修改；
   4. 在交付文档里写清楚"确认 / 不成立 / 改了什么 / 怎么测的"。
   - 不成立的项写明理由后跳过，不要为了凑数硬改。
3. **每批结束都要跑：**
   - `bash StealthApp/scripts/test-core.sh`
   - `bash StealthApp/scripts/test-laya-trigger.sh`
   - `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-p2.noindex test`
   - 当前基线：test-core 99 项、Laya 32 项、XCTest 363 条，0 失败、23 条跳过。

---

## 第 0 批：先把测试环境弄安全（其他批次都依赖它）

后面每批都要反复跑完整测试，所以先保证测试本身不碰宿主机的真实状态。

| 项 | 内容 | 备注 |
|---|---|---|
| P2-25 ① | `NativeTests` 中 3 条真实钥匙串用例（约在 `:498/1074/1110`），加上 `LIVECOPILOT_TEST_SYSTEM_KEYCHAIN == "1"` 的 opt-in 门控，否则 `XCTSkip` | 先核对行号 |
| P2-25 ② | `AppCoordinator(mock: true)` 把隔离的 `settingsDefaults` 注入 `LocalModelManager`、`LayaRuntimeManager`、`AppleSpeechManager`，不再写 `UserDefaults.standard` | 改的是生产代码的初始化，确认非 mock 路径行为不变 |
| P2-25 ③ | `LayaCoordinatorTests` 写入 `/tmp/*-qa` 的 PNG 加门控，或改成写到独立临时目录并清理 | |
| P2-25 ④ | 清掉 5 处 Swift 6 并发和弃用告警；`test-core.sh` 补上 `-target "$(uname -m)-apple-macosx14.0"` | 只清告警，不改语义 |
| P1-14（降级） | `IndexingProgressTests` 等 `await app.shutdown()` 完成后再删临时目录；可选给 `KnowledgeIndex` 加幂等的 `close()`，并在 `shutdown()` 中调用 | 验收标准：完整测试日志里不再出现 `vnode unlinked` |
| P2-25 ⑤ | 9901e70 新功能的单测缺口 | **放到第 3 批**，和对应的 UI 修复一起补 |

---

## 第 1 批：状态与正确性（纯逻辑，能单测，优先做）

| 项 | 内容 | 注意 |
|---|---|---|
| P2-7 | `SessionStore.saveSnapshotConfirmed` 在 await 回来后、`applyOutcome`/`upsertSession` 之前，检查 `!deletedIDs.contains(id)`；已删除的会话也不再写盘 | 已确认。参考现有的 `testDeleteCannotBeUndoneByLateNamingOrAnswer` 写 async 版本 |
| P2-8 | 自动题在入队时就调用了 `conversation.begin`（写入 `handled`）；队列被清空或丢弃时需要回滚，或者推迟到 `drainQuestions` 出队时再写 | 已确认入队时会写。推迟方案会影响去重时机，要验证排队期间同一问题重复到达时仍然只产生一个回答 |
| P2-11 | 翻译遇到 429 或超时进入 `catch` 后仍会写 `completed[line.id]`（`TranscriptTranslationStore.swift:203`），导致退避结束后不再补译 | 已确认。改成只在成功时写入，或在有限重试后写入；注意不要在熔断状态下无限重试 |
| P2-12 | `checkForUpdates()` 的源探测 `Task` 不可取消 | 在 P1-3 修复的基础上改。`cancelDownload()` 现在会清 `mirrorRetryScheduled`，把探测 Task 的取消也合进同一处 |
| P2-13 | `refreshKeyState` 的 `guard !isCheckingKey` 会丢掉交互授权请求；保存 `.live` 时缺少复核；`SecItem*` 阻塞 actor | 先只做前两点。把 `SecItem` 调用移到专用队列涉及钥匙串弹窗线程，风险较高，**不确定就跳过并记录** |
| P2-18 | `AppSettings.init(from:)` 中任一枚举遇到未知 rawValue 会抛错，导致整个设置包重置 | 已确认。逐字段改成 `(try? c.decodeIfPresent(...)) ?? default`。历史页搜索缓存和导出异步化放到后面，优先级低 |
| P2-19 | Chat Completions 收到 `[DONE]` 就当成功完成（`ChatCompletionsProvider.swift:57`），没有要求先收到 `finish_reason: stop` | 已确认。**兼容性风险**：部分兼容网关从不发 `finish_reason`。建议规则：收到过 `finish_reason` 时以它为准；从未收到时，`[DONE]` 加上有正文才算完成。SSE 的 1 MB 累计上限可以一起做 |
| P1-6（降级） | `LayaWorker.perform` 对写管道前就失败的 `invalidInput` 和业务级 `prediction_failed` 不再 `discard()` 杀进程；`LayaRuntimeManager.predict` 对 `invalidInput` 不置 `.failed` | 只做错误分类。**不要**改 60 KB 的上下文上限或 Tokenizer，复核结论是那两条触发不了 |
| P1-10（降级） | `FeedbackView` 的 `ForEach(items.indices)` 改为按 `item.id` 遍历，Binding 也按 id 查找 | |
| P1-11（降级） | `DiagnosticReport.serviceSettings` 的模型名改用 `settings.analysisModel`；只有 `reasoningService == .compatible` 时才输出 host；模型字段做长度、字符集和密钥前缀校验，不合格时替换为 `<redacted>` | |
| P2-6 | 诊断采集的白名单 5 处都加上 `livecopilot-laya` | 已确认 |
| P2-22 | 日志里的错误只记录 `domain` 和 `code`，不记录 `localizedDescription`；`DebugLog` 的目录和文件显式设为 `0o700`/`0o600` | 全局搜一下其他把 `localizedDescription` 写进 `DebugLog` 的地方 |

---

## 第 2 批：防御性加固（低风险，触发概率也低）

| 项 | 内容 | 建议 |
|---|---|---|
| P2-9 | `killOwnedProcess()` 在 `getpgid` 之前先检查 `child.isRunning` | 已确认，一行修改 |
| P2-24 | 模型下载超过 `knownByteCount` 加余量时立即取消，切换到下一个源 | 写一个超大响应的单测 |
| P2-4 | 不再在后台遍历 `_dyld_get_image_*`，改用 `dladdr` 的 `dli_fbase` 取 UUID；load command 加上 `cmdsize` 的边界检查 | 风险很低，可以做；不确定就保持现状 |
| P2-23 | `ServiceEndpoint.make` 对 base 路径也拒绝 `.`、`..`、`%2e` 等 | base URL 是用户自己填的网关，价值低。**可选**。注意：钥匙串账户键会随规范化改变，可能导致已保存的密钥"找不到"，必须做迁移或保持键不变 |
| P2-21（Live 部分） | `OpenAILiveProvider.disconnect()` 的两个 `onCancel` 统一守卫 | 可以和 P2-3 一起看 |

---

## 第 3 批：悬浮窗、交互与文案（需要截图或手动验证）

这些改动没法完全靠单测证明。每项都要附上 `NSHostingView` 渲染截图或复现步骤，截图只用合成内容。

| 项 | 内容 | 注意 |
|---|---|---|
| P1-18（降级） | 左上角缩放角吞掉了 Logo 拖拽区的左上 14×14：给顶栏左侧留出净空，或者在 `OverlayResizeView.hitTest` 里把非外圈的点击让给拖拽视图 | 几何关系已确认（`corner = 28`，Logo 在 x 14–42） |
| P2-2 | 右边缘滚动条只在滑块（knob）命中时才拦截点击；`apply()` 后补调 `tile()` | 现有行为与 `OverlayResizeView.swift:38-39` 的注释"keeps its knob; the rest of the edge still resize"矛盾，可以确认 |
| P2-14 | 高分屏上自动长高超过 1000pt 后，手动缩放首帧会跳回 1000（`maxSize` 固定为 700×1000，见 `OverlayWindow.swift:50`） | 先确认 `OverlayLayout.fitted` 是否真的会超过 `maxSize` |
| P2-15 | 屏幕参数变化时把 `targetScreen` 置 nil（`OverlayWindow.swift:80`），收在副屏的窗口会回到主屏 | 改用 `screenHoldingFrame`。跨屏首次进入那一半需要多显示器验证 |
| P2-16 | 防捕获：检查指针是否在悬浮窗内时，把可见的受保护子窗口的 frame 也算进去 | 共享画面效果需要真机验证 |
| P1-13（暂缓→复现） | Popover 伸出窗外时，贴边逻辑把悬浮窗收起 | **先在真机复现**。复现后再在 interacting 判断里加上可见子窗口或菜单追踪的检测 |
| P2-1 | `layoutSubtreeIfNeeded` 布局重入告警 | **小心**：9901e70 刚改过高度缓动和 `growsToFit`。只去掉冗余的 `layoutSubtreeIfNeeded`，或把调用推迟到下一个主线程周期，并确认流式长高时不出现跳动 |
| P1-9（降级） | `toggleListeningFromShortcut()` 和 `toggleOverlay()` 在 `onboarding.isPresentingGuide` 期间直接返回；`HotkeyManager.swift:142` 补本地化；默认 ⌃⌥L 与已有键位冲突时不回填 | |
| P2-17 | 录制快捷键时，除 F1–F12 外至少要含 ⌃、⌥、⌘ 之一（目前只按 Shift 也能录上，`KeyRecorderView.swift:83`）；菜单栏无障碍标签的中文硬编码（`StealthApp.swift:43`）；停止过程中误显示 "Starting…"（`:70`） | 已确认 |
| P2-5 | `AnswerCleanup`：去掉 `\r`；单独的 "answer (" 不当成标签；同一行内联标签的流式闪烁 | 纯函数，先补单测再改 |
| P2-10 | `LayaTriggerController.setSpeaking` 在本人宽限期附和时不刷新 `lastActivityAt`，也不覆写 `.questionEnd` | 会影响自动触发的时序。改完必须跑 `test-laya-trigger.sh` 并对比延迟 |
| P2-20 | 文案说"明确选择编码"，但没有这个 UI 入口，改成引导用户另存为 UTF-8；PDF 逐页提取时加 `autoreleasepool` | |
| P2-21（UI 部分） | 悬浮窗渲染非证据类的小节标题 | |
| P2-18（剩余） | 历史搜索缓存过滤结果；导出改为异步写盘 | |
| P2-25 ⑤ | 9901e70 的 4 组 UI 单测，跟着上面对应的项一起补 | |

---

## 第 4 批：开发脚本

| 项 | 内容 |
|---|---|
| P1-2（降级） | 只做三处小修：`run.sh:16` 去掉 `\r` 和首尾空白；`OLD_BUILD` 做格式校验；`install-local.py` 的 `production_copies` 和 `run.sh` 补上 `DerivedData.noindex/Build/Products/Release/LiveCopilot.app` 的 `lsregister -u`。**不要**改成由内向外带 `--options runtime` 重签。那是要另行决定的签名策略变更，改了需要用稳定证书做真机验证 |

---

## 不做，或需要先决策（P2 会话里不要动）

| 项 | 原因 | 由谁决定 |
|---|---|---|
| P1-12 第 1 点 | 选择本地向量时会自动迁移 OpenAI 索引，这是显式设计（提交 4916313）。但它和 2.10 发布说明的措辞冲突，属于产品决策 | 用户。第 2、3 点（复用推理进程、`beginIndexing` 进度计数）可以放进第 1 批 |
| P1-5 | 冷加载期间对开场首题补评，涉及"期间本人已回答"等状态，属于设计改动 | 用户或单独排期 |
| P1-16 | 纯声学阈值，没有录音证据就调，可能让回声漏放回归 | 需要真机录音 |
| P2-3 | Live 服务端对旧或空 `delegation_id` 的实际行为未知 | 需要用合成语料做 opt-in 真实集成验证后再改 |
| P1-7 中文分词 | 改 `LexicalTokenizer.terms` 会改变索引文本，所有 FTS 索引都要重建 | 单独排期，并配套迁移方案 |
| P1-4 翻译同步 | 只是一时延迟，下一次 ingest 就会补上 | 不做 |

---

## 交付物

Gemini 完成后，写一份 `docs/CODE_REVIEW_2_13_P2_FIXES.md`，格式参照 P1 修复文档。每项写明"确认或不成立 / 改动的文件和行号 / 对应测试 / 剩余风险"。另外列出每批结束时三条验证命令的实际输出摘要，以及跳过的项和跳过原因。
