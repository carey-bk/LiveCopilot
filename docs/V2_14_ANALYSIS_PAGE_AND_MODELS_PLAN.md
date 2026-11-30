# 2.14 计划：回答模型更新、Claude 接入、「分析与回答」页重构

- **依据**：`reports/LiveCopilot 2.14 回答模型更新与 Claude 接入.md（本地研究报告，未入库）`（下称"报告"，公开资料核对至 2026-11-28）。
- **基线**：`main` = `776c5da`（含 2.13 审查修复）。当前基线：test-core 99 项、Laya 32 项、XCTest 379 条，0 失败。
- **范围**：只做下面四批。不改语音、回声、Laya、知识库检索逻辑。

## 涉及的主要文件

- 模型目录与预设：`Core/AnalysisModelCatalog.swift`、`Core/AnalysisPresets.swift`、`Core/Domain.swift`（`ReasoningService`、`AnalysisConnection`、解码缺省）
- 价格与性能：`Core/AnalysisPricing.swift`、`Core/AnalysisPerformance.swift`、`Core/AnalysisConfigurations.swift`、`Resources/AnalysisConfigurations.json`
- 请求：`Providers/ChatCompletionsProvider.swift`、`Providers/OpenAIHTTP.swift`（Responses、`ServerSentEvents`）、`ReasoningProviderFactory`
- 凭据：`CredentialReference` / `CredentialVault`，Keychain service `LiveCopilot-OpenAI`
- 页面：`Settings/SettingsView+Services.swift`（`ServiceRole.analysisAndAnswers`）、`Settings/AnalysisPerformanceCard.swift`、`Settings/ServiceSelectionGuide.swift`、`Settings/PresetAnalysisSettings.swift`，以及 onboarding 里的推荐卡

## 第 1 批：模型目录更新（数据层，不动页面结构）

按报告"发布建议"和"目录、预设和旧设置"两节执行：

- 新增 `gpt-6.2-sol`（Low）、`gpt-6.1-terra`（Off）、`qwen4-max`（Off，开启时 low/high/xhigh）、`kimi-k3.1-pro` 和 `kimi-k3.1-pro-highspeed`（只用 effort，不发旧的思考开关）。DeepSeek 别名已指向 1017，需要核对显示名。
- 每个模型用一张能力表描述：是否能关闭思考、允许哪些 effort、支持哪些服务档位。去掉"只对精确的 `kimi-k3` 特判"和"新模型套用旧 Flash 规则"这类路径。
- **推荐保持保守**：报告说 6.2 Sol 的公开首答慢于旧 Sol，所以**先不改默认推荐**，新型号只开放手动选用。推荐什么时候切换，等跑完基准、由用户决定。
- 已保存的模型 ID、档位、端点、自定义 ID 一律保留。K2.6 用户继续可用，并在界面上提示迁移。
- 价格与性能解耦：价格记录币种、计费条件和核对日期；性能按"服务商 + 模型 + 端点/地区 + 思考档位 + 处理档位"匹配，匹配不上就显示"暂无同配置数据"。DeepSeek 显示峰谷价。`FeaturedAnalysisConfiguration.title` 改为按实际配置生成，不再写死 Low。

## 第 2 批：Anthropic（Claude）原生接入（逻辑层，界面只做最小入口）

按报告"Claude API 接入"一节执行：

- 新增服务商 Anthropic，使用独立的 Keychain 凭据引用。请求发往 `POST https://api.anthropic.com/v1/messages`，带 `anthropic-version` 请求头。
- 写一个独立的 Messages 适配器，复用 `HTTPTransport` 和 `ServerSentEvents`。字段映射：`instructions` 对应 `system`，`input` 对应 user message；`thinking: adaptive`，`output_config.effort`。不发采样参数。
- 流式事件：`message_start` 记为首个服务事件；只有非空的 `text_delta` 才输出正文；收到 `message_stop`、允许的结束原因、并且有正文才算成功。截断、提前断流、SSE error 都要保留已收到的部分正文，并给出明确状态。取消要传到网络请求。
- 错误码 401/403/404/429/529 要能区分开。连接测试走现有的 `AnalysisConnectionProbe`。
- 和 2.13 已有逻辑的衔接：会话命名和转写翻译走 `AppCoordinator.lightweightThinking`，标题上限是 1024。Claude 也要覆盖这两条路径。
- 首发模型：Sonnet 5.5（Low，作推荐）、Haiku 5.5（Low，经济选项）、Opus 5.5（只能手动选）。

## 第 3 批：「分析与回答」页面重构方案（先出方案，**停下等用户确认**）

- 现状审计：用 `NSHostingView` 渲染当前页面的中英文截图，宽度至少 2 种，内容只用合成数据。列出布局问题，比如信息层级、服务商和模型的选择流程、价格/性能卡的位置、推荐与"已应用"的状态、错误和未配置的状态，以及新增 Claude 后的服务商列表。
- 输出一份重构方案：新的页面结构（线框或文字描述即可）、交互流程，以及哪些组件复用、哪些新写。
- **方案经用户确认之前，不改页面代码。**

## 第 4 批：按确认的方案实现页面

- 遵守现有设计系统（`Support/DesignSystem.swift`、`LC.*`），中英文本地化完整，最小窗口尺寸下不溢出。
- onboarding 的推荐卡和设置页保持一致。
- 交付前后对比截图。

## 每批验证

- `bash StealthApp/scripts/test-core.sh`
- `bash StealthApp/scripts/test-laya-trigger.sh`
- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-214.noindex test`
- 新逻辑都要有测试，测试只用离线 fixture：请求体字段、SSE 分片与结束、截断和部分正文、错误映射、取消、旧设置的解码和迁移、切换服务商时凭据互不串用。
- 不调用真实付费 API。报告里的性能数字都是公开快照，不能写成"本机实测"。
