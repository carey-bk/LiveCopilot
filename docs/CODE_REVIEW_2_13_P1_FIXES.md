# LiveCopilot 2.13 代码审查 P1 修复说明（供 Gemini 复审）

- **对应报告**：Gemini《LiveCopilot 2.13 发布前全仓深度代码审查与分层修复报告》（基线 `HEAD = e7dda7a`）
- **本次范围**：仅处理逐行复核后确认属实的 7 项 P1。P2 本轮不推进。其余 11 项 P1 不改或降级，理由见第三节。
- **改动状态**：工作区未提交。查看全部改动用 `git diff`，共 12 个文件，+262 / −35 行。
- **请 Gemini 复审**：(1) 第二节每项修复是否正确、是否引入回归；(2) 第三节不修或降级的理由是否成立；(3) 第四节列出的开放问题。

---

## 一、验证结果

| 命令 | 结果 |
|---|---|
| `bash StealthApp/scripts/test-core.sh` | 99 deterministic checks passed |
| `bash StealthApp/scripts/test-laya-trigger.sh` | 32 checks passed |
| `xcodebuild … test -only-testing:` HybridLanguageTests / AppUpdateTests / HistoryTests / LayaCoordinatorTests | 150 条执行：0 失败，11 跳过（均为原有门控跳过） |
| 本次新增 7 条测试单独运行 | 7/7 passed，均实际执行，无 skip |
| 完整 `xcodebuild test`（`env -u OPENAI_API_KEY`） | 补丁后 364 条执行：0 失败，23 跳过；`** TEST SUCCEEDED **` |

未做的验证：
- 新测试没有在"未修复的代码"上验证过会失败。原因是它们调用了本次新增的 API（`defersErrorToMirrorRetry`、`lightweightThinking`、`coverageText`、`remainder`），回退源码后无法编译。复审时请从逻辑上判断，这些测试是否真的覆盖了原缺陷。
- 没有任何真机、真实声学或真实 Sparkle 网络验证。

---

## 二、已修复的 P1（7 项）

### P1-1 新监听会话把上一场已归档的回答作为上下文发出

- **根因**：`completedReplies(excluding:)` 只按 `answers` 过滤。`Stop` 后悬浮窗保留上一场的回答供查看，`start()` 清空了 transcript、conversation 和 `sessionAnswerIDs`，但没有清空 `answers`。所以新会话的 `Recent suggested answers` 和 `RetrievalQuery.formulate(previousAnswer:)` 都会带上旧回答。
- **修改**：`StealthApp/Sources/Stealth/Stores/AppCoordinator.swift:2201-2203` 增加过滤条件 `sessionAnswerIDs.contains($0.id)`。
  - 所有生成回答的入口都会先 `sessionAnswerIDs.insert`：`ask` 在 `:2004` 附近，排队的自动题在 `syncQueuedAnswers`。
  - 无监听、连续手动提问时属于同一会话，行为不变。
- **未采纳**：报告建议在 `start()` 里同时清空 `supersededAnswerIDs` / `mergedAnswerIDs`。这两个集合只影响旧回答卡片的显示状态，不影响上下文，所以没有改。
- **测试**：`HybridLanguageTests.testNewSessionDoesNotSendArchivedAnswers`（`StealthApp/Tests/HybridLanguageTests.swift:199`）。流程是：手动提问 → `start()` → 再提问。断言第二个请求的 `recentAnswers` 为空，input 不含旧回答，检索词也不含旧回答的关键词。
- **请复审**：是否还有其他路径读取 `answers` 作为上下文，但没有经过 `completedReplies`？

- **真机测试后的产品调整（2026-11-28）**：用户确认，停止监听后再开始，应当延续同一场对话，直到点 ↻ 或退出应用。因此 `start()` 不再清空转写、对话和回答，而是通过 `resumableSession` 续上刚归档的那条历史记录（同一个 ID；用户手动改过的标题保留）。停止后直接手动提问，也会续上这场会话。`completedReplies` 按 `sessionAnswerIDs` 过滤的逻辑保留：续上会话时会恢复这些 ID，点 ↻ 后回答本身也会被清空。原来的测试 `testNewSessionDoesNotSendArchivedAnswers` 已替换为 `testStartAfterStopContinuesTheSession`、`testResetConversationStartsANewSession` 和 `testContinuedSessionKeepsManualTitle`。

### P1-3 下载阶段网络失败时，香港镜像回退会放弃安装，并提前弹出失败框

- **根因**：
  1. `found()` 在 `reply(.install)` 之前就清空了 `requestedInstall`。下载失败后，`didAbortWithError` 判断为非用户发起，改走后台检查；镜像返回新版本时，`found()` 只会 `dismiss`。
  2. `showUpdaterError` 无条件调用 `fail()` 进入 `.failed`，`UpdateSettingsView` 立即弹出失败提示。
- **修改**（`StealthApp/Sources/Stealth/Support/AppUpdateController.swift`）：
  - 新增 `pendingInstall`（`:63`）。在 `found()` 授权安装时记录（`:278`），在以下位置清空：`extracting()`（`:312`）、`ready()`（`:302`）、`cancelDownload()`（`:191`）、最终失败路径（`:257`）。`fail()` 和 `dismissInstallation()` 不清空它，因为它就是为下一次重试保留的。
  - `didAbortWithError` 做镜像重试时，`install = requestedInstall ?? pendingInstall`。0.5 秒后在闭包里重新设置 `requestedInstall` 和 `manualCheck = true`，再调用 `checkForUpdates()`（`:242-252`）。这样镜像返回时 `found()` 会再次授权安装；重设放在闭包里，期间即使 `dismissInstallation()` 清了状态也不受影响。
  - 新增 `mirrorRetryScheduled`（`:65`）和 `defersErrorToMirrorRetry(_:)`（`:285`）。`showUpdaterError` 遇到"即将或已经安排镜像重试"的网络错误时，不调用 `fail()`，只 `acknowledgement()`。两个条件取或，因此不论 Sparkle 先调 user driver 还是先调 delegate，都不会闪出失败。
  - 镜像上再次失败时，`retriedOnMirror == true` 且 `usesMirror() == true`，错误照常显示。
  - **补丁 1：等待期间保持进度状态。** 新增 `awaitingMirrorAbort`（`:67`）：`defersErrorToMirrorRetry` 推迟了一个错误、但 Sparkle 的 abort 还没到时，它为 true；`didAbortWithError` 一进来就清掉它（`:243`）。`mirrorRetryPending` 是它和 `mirrorRetryScheduled` 的或（`:69`）。等待期间 Sparkle 会对失败的那次尝试调用 `dismissUpdateInstallation`，这时 `dismissInstallation()` 只清 `cancellation`/`installReply`，保留 `phase`（`.downloading`/`.checking`）、`requestedInstall` 和 `manualCheck`（`:330-333`）。所以无论 Sparkle 先调 dismiss 还是先调 abort，界面都不会跳回 `.available`，用户发起的标记也不会丢。
  - **补丁 2：重试前检查是否被阻塞。** 0.5 秒后重试闭包先检查 `blockingReason() == nil`（`:257`）。如果等待期间用户开始了监听、索引或模型准备，就不发起重试，清空安装授权：用户发起的显示"请先结束监听、索引或模型准备，再检查更新。"，后台检查则设 `deferredCheck`，等不再阻塞时再查。以前这种情况会被 `mayPerform` 拒绝，再落入"检查或更新失败，请检查网络"的误导提示。
  - `cancelDownload()` 同时清掉 `mirrorRetryScheduled` 和 `awaitingMirrorAbort`（`:197`）。
- **测试**：`AppUpdateTests.testNetworkFailureBeforeMirrorRetryIsNotShownAsFailure`（`StealthApp/Tests/AppUpdateTests.swift:204`）。覆盖三种情况：NSURL 错误和 Sparkle 2001 下载错误会被推迟；签名错误 3001 不推迟；已在镜像上时不推迟。
- **补丁测试**：`AppUpdateTests.testDismissalWhileAwaitingMirrorRetryKeepsPhase`（`:219`）。推迟一个网络错误后，`dismissInstallation()` 不改 phase；`cancelDownload()` 之后，dismiss 恢复原来的重置行为。
- **测试盲区**：`didAbortWithError` 需要真实的 `SPUUpdater` 实例，重试闭包（包括补丁 2 的阻塞分支）没有单测。
- **请复审**：
  1. Sparkle 2 的回调顺序：`showUpdaterError` 推迟后立即 `acknowledgement()`，之后是否一定会调用 `updater(_:didAbortWithError:)`？如果某种网络错误只走 user driver、不走 delegate abort，phase 会停在 `.downloading`，这是本修复的主要风险点。
  2. 0.5 秒重试窗口内用户点"取消下载"的竞态已处理：`cancelDownload()` 会把 `mirrorRetryScheduled` 置为 false，闭包开头检查这个标记，未通过则直接返回，不会重新授权安装。请确认没有其他取消入口绕过 `cancelDownload()`。注意：补丁 1 之后，等待期间的 `dismissUpdateInstallation` 被**有意**当作"失败尝试的收尾"而不是"用户取消"。本应用自己实现了 user driver，没有 Sparkle 自带的取消 UI，所以用户取消只会走 `cancelDownload()`。
  3. 补丁 1 加大了第 1 点的风险：如果推迟了错误而 abort 一直不来，`awaitingMirrorAbort` 会一直为 true，phase 停在 `.downloading`，之后的 dismiss 也都被忽略，直到用户点"取消下载"或重启应用。是否需要加一个超时兜底（比如 10 秒内没收到 abort 就按失败处理）？

### P1-8 Arctic 查询时，旧模型文档的关键词命中被语义下限过滤删光

- **根因**：`rankedSources` 只为同模型分块计算余弦相似度。旧模型分块的 `similarities[id]` 为 nil，被 `?? 0` 当作 0，再被 `>= 0.24` 的下限过滤掉。这违背了设置页"旧索引仍可关键词检索"的说明。
- **修改**：`StealthApp/Sources/Stealth/Knowledge/KnowledgeIndex.swift:260` 改为 `lex.filter { $0.embeddingModel != model || (similarities[$0.id] ?? 0) >= 0.24 }`。两个分支（有 dense cache 和无 cache）对同模型词法命中都已经填好相似度，不需要额外处理。
- **测试**：`HybridLanguageTests.testOlderModelDocumentsKeepKeywordHitsUnderArcticQuery`（`:525`）。分别用 `denseCacheBytes` 为 0 和 64 MB 跑一次：库里同时有 `text-embedding-3-small` 文档和 Arctic 文档，Arctic 查询仍能命中旧文档。
- **请复审**：旧模型的分块没有语义分，在 RRF 融合里只靠词法排名。是否需要额外降低其 `relevance`？目前 `lexicalCoverage >= 0.6` 才算 strong。

### P1-7 追问时，最近 600 字对话把 coverage 分母撑大，词法命中被 `>= 0.25` 过滤归零

- **根因**：`followUp == true` 时，`RetrievalQuery.lexical` 会拼入 `recent.suffix(600)`，用来扩大 FTS 召回。但 coverage 的分母也取自 `lexical`，于是几百个对话噪音词稀释了真实命中。
- **修改**：
  - `StealthApp/Sources/Stealth/Core/Domain.swift:215-230`：新增 `coverageSource`，内容是问题加上一问和上一答的关键词，不含 recent transcript；新增 `coverageText`（默认回退到 `lexical`，兼容手工构造的查询）。FTS 查询仍用完整的 `lexical`，召回不变。
  - `StealthApp/Sources/Stealth/Knowledge/KnowledgeIndex.swift:218`：coverage 改用 `query.coverageText`。
- **未采纳**：报告关于中文分词的第 2 条建议（不再保留整段长 token、切分汉字和字母边界）没有做。复核后整段长 token 只让分母加 1，影响有限；而改分词会改变索引侧的 `indexedText`，需要重建全部 FTS 索引，范围超出本次 P1。
- **测试**：`HybridLanguageTests.testFollowUpTranscriptDoesNotDiluteLexicalCoverage`（`:539`）。场景是追问加 60 个噪音词，并且没有向量（纯词法回退）。断言仍能召回目标块，FTS 的 lexical 仍包含 transcript，coverageText 不包含。
- **请复审**：`lexicalCoverage` 也用于显示 relevance（strong/partial）。分母变小后 strong 会更容易出现，这是否可以接受？

### P1-15 精简模式下打开"悬浮窗提示"，提示不可见，`guidanceActive` 卡住导致贴边失效

- **根因**：`OverlayFirstUseTip` 只在 `!answerOnly` 时渲染的 `voiceSection` 里。
- **与报告修法不同**：报告建议设置 `coordinator.settings.overlayAnswerOnly = false`，但这个设置并不存在。精简模式实际是 `OverlayView` 中的 `@AppStorage("overlayAnswerOnly")`，存储在 `coordinator.settingsDefaults` 里。
- **修改**：`StealthApp/Sources/Stealth/Overlay/OverlayView.swift:122` 增加 `.onChange(of: onboarding.visibleTip, initial: true)`：提示出现时如果处于精简模式，切回完整模式。这一处覆盖了全部入口：设置页"悬浮窗提示"、`replayTips()`、首次引导，以及重启后仍处于 active 的 tour（靠 `initial: true`）。
- **测试**：`HybridLanguageTests.testOverlayTipsLeaveAnswersOnlyMode`（`:760`）。在真实 `NSHostingView` 中验证：没有提示时保持精简模式；`replayTips()` 后，`overlayAnswerOnly` 被写回 false。
- **请复审**：提示结束后不会自动恢复精简模式，用户需要手动切回。这是有意为之，避免记录额外状态。是否可以接受？

### P1-17 会话自动命名沿用回答的高思考档位，512 token 上限被隐藏推理耗尽

- **修改**：
  - `StealthApp/Sources/Stealth/Stores/AppCoordinator.swift:1793`：把翻译已有的"降档"逻辑抽成 `lightweightThinking(_:)`。模型支持就用 `.disabled`，否则用 `.low`，再否则用 `.modelDefault`。翻译和 `nameSession`（`:1805`）共用这个函数，翻译的行为不变。
  - 标题请求的输出上限从 512 提高到 1024：`OpenAIHTTP.swift:186`、`ChatCompletionsProvider.swift:17`。这是给无法关闭思考的模型（如 `gpt-6.1-sol`、GLM、Kimi K3）留余量。标题本身很短，这个上限只约束隐藏推理部分。
- **测试**：`HistoryTests.testNamingUsesLightweightThinkingAndRoomyTitleCap`（`StealthApp/Tests/HistoryTests.swift:103`）。DeepSeek 设为 `max` 时降到 `.disabled`；`gpt-6.1-sol` 设为 `xhigh` 时降到 `.low`，且只改思考档位；Responses 请求体中 `max_output_tokens == 1024`。
- **请复审**：1024 是否足够？各家计费对 `max_tokens` 上限本身不收费，按实际用量计费，这一点需要真机或账单确认。

### P1-4 Apple 先提交长预览的前半句，同一句话出现两行

- **根因**：远端开口时，`preserveOwnPreview` 会保存整条长预览。Apple 随后先发出前半句的 final；`settles(长预览, into: 短final)` 达不到 80% 匹配，于是另起一行。而 `protectedPreview` 已经被清空，后续分段继续接在新行后面，结果同一句话完整出现两遍。
- **修改**（`StealthApp/Sources/Stealth/Stores/TranscriptStore.swift`）：
  - `protectedPreview` 增加 `settled` 字段（`:81`），表示同一行上已经由前面的 final 确认的部分。行内容等于 `settled` 加待确认部分。
  - 新增 `remainder(of:after:)`（`:129`）。判断条件是 `settles(final, into: preview)`，即 final 是预览的开头，且预览比 final 更长；满足时返回预览中尚未确认的余下部分（去掉开头的标点和空白）。
  - `ingest` 中三种情况：
    1. 余下部分被下一个 final 确认：把它绑定到原行，内容为 `settled + final`。
    2. final 只确认了开头：原行显示 `settled + final + 余下部分`，并把余下部分作为新的 `protectedPreview` 等待下一个 final。
    3. 余下部分被识别器改写成别的内容：
       - **补丁**：如果新 final 紧接在已确认部分之后（与 `lastFragmentEnd[.you]` 相距 `< 1600ms`），仍视为同一句话，直接绑回原行，内容为 `settled + final`（`:222`）。这样即使原行后面已经插入了 `.them` 行也能合并。修补前这种情况会因为末行是 `.them` 而另起新行。
       - 不满足时，调用 `retireUnconfirmedRest`，把原行回退为只保留 `settled`，然后走原有的合并或新行逻辑。
  - **补丁：统一回退未确认的余下部分。** 新增 `retireUnconfirmedRest(_:)`（`:106`）。余下部分不会再被确认的所有路径都会调用它：第二次 `preserveOwnPreview` 没有确认它（`:96`）、超过 12 秒、final 为空、行已不存在、改写后的 final 不连续（`:229`）。只有当行内容仍然**恰好**是"已确认部分 + 余下部分"这段临时文本时才回退，已经被分段修订改写过的内容不动。
  - 新增 `joined(_:_:)`（`:141`）：两侧都是 ASCII 字母、数字或标点时补一个空格，中文不补。
  - 12 秒窗口从每个分段 final 的 `receivedAt` 重新计时。
- **未采纳**：报告第 2 条"`preserveOwnPreview` 后同步 `translation.update`"。复核后这只是一时延迟，下一次 `ingest` 时 `AppCoordinator` 会调用 `translation.update(lines:)`，不会永久漏译，按 P2 处理。
- **测试**：`LayaCoordinatorTests.testSegmentedOwnFinalsSettleOnePreservedLine`（`StealthApp/Tests/LayaCoordinatorTests.swift:796`）。覆盖以下情况：
  - 中文两段 final 合成一行
  - 英文保留空格
  - 余下部分被改写、且中间**插入了 `.them` 行**时，仍合回原行
  - 间隔超过 1600ms 的无关 final 另起一行，并回退余下部分
  - 第二次 `preserveOwnPreview` 回退余下部分
  - 超过 12 秒后回退余下部分
  - 无关句子时 `remainder` 返回 nil原有的 `testRevisedOwnFinalReplacesPreservedPreviewInsteadOfDuplicating` 和 `testDelayedOwnFinalUpdatesPreservedLineAcrossRemoteQuestion` 仍然通过。
- **请复审**：
  1. 第 3 种情况的取舍：如果余下部分从未被确认，而下一个 final 是不相干的新句子，余下部分的预览文字会丢失。我认为这比重复显示更好，因为识别器通常会以某种形式确认这段语音。另外，超过 12 秒的回退只在下一次 `ingest` 或 `preserveOwnPreview` 时发生，没有定时器；如果之后再也没有本人语音，临时的余下部分会一直显示。
  2. `< 1600ms` 就视为同一句话：如果用户真的在 1.6 秒内另起一句，而远端这时插话，这句会被并回原行。这和原有合并规则的判断一致。
  3. 分段修订路径（`ingest` 第一个分支，按 `fragmentsByLine` 重算 content）不包含临时的余下部分。如果第一段 final 自身又被修订，行内容会暂时只剩已确认的 fragment，直到下一段到来。
  4. Apple 是否真的会做"前半句先 final"的分段提交，需要 macOS 26 真机长句验证（即报告真机清单第 4 项）。

---

## 三、未修复或降级的 P1（11 项）及理由

| 项 | 结论 | 依据 |
|---|---|---|
| **P1-2** run.sh 签名 | 降为 P2（开发工具） | `run.sh` 只是本机开发安装脚本，正式分发走 `sign-distribution.py`。开发包的 build 号是当前日期时间，高于 feed，Sparkle 不会给它推更新，所以"XPC 宿主身份失配"在这条链路上触发不了。"加 `--options runtime` 后 Library Validation 崩溃"是对一个假设性修改的推演，不是现有缺陷。报告"已验证"的 `codesign -dv` 检查的是 `build/SparkleTools` 中间产物，不是安装后的 app。真实存在的小问题：`install-local.py` 的 `production_copies` 没有包含 `DerivedData.noindex` 路径，`.signing/identity` 没有去掉 `\r`。 |
| **P1-5** Laya 冷加载期间的开场首题 | 降为 P2 | 逻辑属实：加载期间 `submitLaya` 早退，就绪后不会补评。但只有远端在 Laya 加载期间（1–5 秒）说完整句，且之后没有任何新的 partial 或 final 时才会漏掉，窗口很窄。补评还要处理"期间本人已经回答"等状态，改动面较大。 |
| **P1-6** Laya 错误一律杀进程并锁死 `.failed` | 基本误判，降为 P2 加固 | 三个触发条件都不成立或极难触发：(1) `layaContext` 上限 60 KB，`JSONSerialization` 不会转义中文，二次转义后约 65 KB，远低于 `maxLine = 131072`；(2) `Tokenizer.swift:216` 的 `budget <= 0` 需要 latest 以外的开销超过整个预算，而此时 turns 为空，走不到；(3) 取消时 `LayaRuntimeManager.cancel()/shutdown()` 会让 `epoch &+= 1`，`predict` 只在 `stamp == epoch` 时才置 `.failed`，而 `LayaTriggerController.predictionTask` 只在 deinit 中取消。剩下的真实路径（15 秒超时或进程崩溃后置 `.failed`）属于有意设计。 |
| **P1-9** ⌃⌥L 在引导期可用、旧键位冲突 | 降为 P2 | `toggleListeningFromShortcut` 确实没有检查 `onboarding.isPresentingGuide`，但只有用户在引导期主动按全局快捷键才会触发。旧键位冲突只影响恰好自定义成 ⌃⌥L 的用户，且 Carbon 会返回冲突错误，不会崩溃。 |
| **P1-10** FeedbackView `items?[index]` 越界 | 降为 P2 | `collect()` 原地替换 `items` 而不是先置 nil，SwiftUI 旧 Binding 理论上可能越界，这是已知的 SwiftUI 陷阱。但没有复现，也没有崩溃日志。修起来很便宜（改用 id 定位），建议在 P2 批次处理。 |
| **P1-11** 诊断摘要的模型字段和端点 | 降为 P2 | Qwen/GLM/Kimi 显示成 `reasoningModel` 属实，但只影响诊断准确性。"写入公开 GitHub Issue"的说法夸大了：`issueURL` 打开的是预填表单，用户确认后才会提交，内容并不会自动公开。 |
| **P1-12** 启动迁移覆写 OpenAI 索引 | 第 1 点视为设计意图，第 2、3 点降为 P2 | `includeRemote = embeddingService == .local` 是显式参数，在提交 4916313 中引入，测试用 `includeRemote: true` 覆盖。选择本地向量后，OpenAI 向量本来就无法用于语义查询，迁移到 Arctic 符合"本地优先"。但它和 `docs/releases/2.10.0.md` 中"需要在知识库中重新建立"的措辞有冲突，需要产品决定，不应由审查直接改。新建第二个 `LocalEmbeddingProvider` 和缺少 `beginIndexing` 进度计数属于资源和 UI 问题。 |
| **P1-13** Popover 伸出窗外时被贴边收起 | 暂缓，需真机复现 | 代码路径成立：`pollEdge` 的 interacting 判断不包含子窗口或菜单追踪。但 NSPopover 是否算 `childWindows`、菜单追踪时 `.common` 模式下的计时器行为，都需要真机确认后才能选对判定条件。如果复现，建议优先修。 |
| **P1-14** SQLite `vnode unlinked` 告警 | 降为 P2（测试卫生） | 告警来自 `IndexingProgressTests` 在 `defer { Task { await app.shutdown() } }` 还没完成时就删除了临时目录。生产环境中 `KnowledgeIndex.deinit` 会 `sqlite3_close`，WAL 在提交时已经持久化，进程退出也会释放句柄，没有数据风险。归入 P2-25 的测试隔离一起处理。 |
| **P1-16** 外放模式下短确认词被误判为回声 | 暂缓，需真机 | 纯声学阈值的推演（240ms、8–12 dB、1.0s 回溯），没有录音证据。在调参前改阈值，可能让 9901e70 刚修好的回声漏放回归。 |
| **P1-18** Logo 左上 14×14 区域落入缩放角 | 降为 P2 | 几何关系核实属实：`corner = 28`，Logo 区域 x 方向是 14–42，左上 14×14 会被缩放角截走。但这只是 Logo 拖拽区的四分之一，其余部分和顶栏空白处都能正常拖拽。修起来便宜，建议在 P2 批次处理。 |

---

## 三点五、Gemini 复审结论（补丁轮之后）

- **P1-3**：Gemini 对 Sparkle 2.10.0（arm64）做了反汇编，确认的回调顺序是：`showUpdaterError` → `acknowledgement` → 经一次主队列异步派发 → `dismissUpdateInstallation` → 紧接着同步调用 `updater(_:didAbortWithError:)`。所以在 2.10.0 下不会出现"错误被推迟了、abort 却一直不来"的路径，不加超时兜底。偏移地址 Claude 没有逐条核对，但确认了本地构建内嵌的 Sparkle 是 2.10.0。这个前提已写进代码注释（`defersErrorToMirrorRetry`、`dismissInstallation`）和 `docs/RELEASING.md` 的 Sparkle 一节：以后升级 Sparkle 时必须重新核对。
- **P1-4**：同意不为 12 秒过期设定时器。用户说完半句后不再开口时，保留预览文字比突然抹掉更好。`< 1600ms` 合并标尺和分段修订的兜底也确认没有问题。

## 四、请 Gemini 重点判断的开放问题

1. **P1-3**：在 Sparkle 2.x 中，网络失败是否一定先调用 `showUpdaterError`、再调用 `updater(_:didAbortWithError:)`？是否存在只走其中一个的路径？
2. **P1-3**：取消下载时撤销镜像重试的做法是否完整（见 P1-3 第 2 个复审问题）？
3. **P1-4**：第 3 种情况"丢弃被改写的余下部分"这个取舍是否合理？
4. **P1-12**：你是否同意它是设计意图？如果不同意，请引用能说明"不应迁移远端索引"的需求文档条目。
5. **P1-6**：如果你仍认为是 P1，请给出能实际触发的输入（具体的上下文大小或字符构成）。

---

## 五、完整 XCTest 结果

- **补丁轮（P1-4 合并与回退、P1-3 等待期状态）完成后重跑**：同一命令 **364 条执行，0 失败，23 跳过**，`TEST SUCCEEDED`；test-core 99 项、Laya 32 项也都通过。多出的 1 条是新增的 `testDismissalWhileAwaitingMirrorRetryKeepsPhase`。下面几条是首轮的记录。

- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-p1fix.noindex test`：**363 条执行，0 失败，23 跳过**，`TEST SUCCEEDED`。
- 这次完整运行开始后，又补了一处 P1-3 的取消竞态处理（`cancelDownload()` 撤销镜像重试）。补完后单独重跑了 `AppUpdateTests`：14 条执行，0 失败，2 条为原有跳过。
- 运行日志里仍有报告 P1-14 和 P2-1 提到的 SQLite `vnode unlinked` 告警和 AppKit 布局重入告警，共 7 处。本次未处理，按 P2 保留。
