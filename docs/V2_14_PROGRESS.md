# LiveCopilot 2.14 开发进度记录

分支：`feature/2.14-analysis-models`（基于 `main` = `776c5da`）
计划依据：`docs/V2_14_ANALYSIS_PAGE_AND_MODELS_PLAN.md`
模型与协议参考：`/Users/careyzhang/Documents/Codex Project/2609 LiveCopilot/reports/LiveCopilot 2.14 回答模型更新与 Claude 接入.md`

---

## 第 1 批：模型目录更新（数据层）

### 改动文件与要点
- `StealthApp/Sources/Stealth/Core/AnalysisModelCatalog.swift`
  - 为 `AnalysisModel` 引入模型级能力表：`modes`、`recommendedThinking`、`processingModes`、`wireStyle`（`ThinkingWireStyle`）、`thinkingAliases`、`canDisableThinking`、`supportsFastProcessing` 与可选迁移提示（`deprecationNoticeEN`/`ZH`）。
  - 新增 5 款模型（均仅开放手动选用，不改各服务商默认推荐）：
    - OpenAI：`gpt-6.2-sol`（`GPT-6.2 Sol`，推荐思考 `low`，支持 `standard`/`fast`）、`gpt-6.1-terra`（`GPT-6.1 Terra`，推荐思考 `disabled`，支持 `standard`/`fast`）
    - Qwen：`qwen4-max`（`Qwen4 Max`，推荐思考 `disabled`，支持 `disabled`/`low`/`high`/`xhigh`，保留有效 `high` 不套用旧 Flash 映射规则）
    - Kimi：`kimi-k3.1-pro`（`Kimi K3.1 Pro`）、`kimi-k3.1-pro-highspeed`（`Kimi K3.1 Pro Highspeed`），两者均配置为 `kimiEffortOnly`，只发 `reasoning_effort`、不发旧 K2 思考开关
  - 核对并更新 DeepSeek 显示名为 `DeepSeek V4.1 Flash 1017`。
  - 为 `kimi-k2.6` 添加停服迁移提示（保留 K2.6 可用状态与原配置）。
  - `supportsOpenAIFast` 改为读取模型能力表，去掉硬编码模型 ID 列表。
- `StealthApp/Sources/Stealth/Providers/ChatCompletionsProvider.swift`
  - 去掉对精确 `"kimi-k3"` 的特判，统一按 `AnalysisModel.wireStyle` 组装思考与 effort 参数；未收录的自定义模型不发送任何可选推理字段。
- `StealthApp/Sources/Stealth/Core/AnalysisPricing.swift`
  - 与 `AnalysisConfigurations.json` 解耦，`AnalysisPricing.quotes` 成为唯一价格数据源，按 `(model, route, processing, currency)` 精确匹配，记录币种、核对日期（`2026-10-11` / `2026-11-28`）与计费条件。
  - 新增 `peakInput`/`peakOutput` 峰谷价字段，DeepSeek 同时呈现低峰与高峰报价（CNY 1/4 低峰、2/8 高峰；USD 0.15/0.60 低峰、0.30/1.20 高峰）。
  - 补全 `gpt-6.2-sol`、`gpt-6.1-terra`（Standard & Fast）、`qwen3.8-flash`（新加坡国际 USD 0.15/0.47）、`qwen4-max`（北京 CNY 10/30、新加坡国际 USD 1.50/4.50）、`kimi-k3.1-pro` 与 `kimi-k3.1-pro-highspeed`（中国 CNY 与国际 USD）报价。
- `StealthApp/Sources/Stealth/Core/AnalysisPerformance.swift`
  - 引入 `AnalysisPerformanceSourceKind` 区分 10 月历史快照、11 月 AA Performance v3 公开快照、第三方网关参考、社区参考与本地实测。
  - 严格按 5 元组 `(service, model, route, effort, processing)` 匹配公开快照，国际路由不再借用国内路由数据，Fast 档位不再借用 Standard 数据；匹配不上返回 `nil`。
  - 补充 `gpt-6.2-sol`（Low/Medium Standard）与 `gpt-6.1-terra`（Off/Low Standard）的 2026-11-28 AA v3 公开快照（标注为公开快照，非本机实测）。
- `StealthApp/Sources/Stealth/Core/AnalysisConfigurations.swift`
  - `FeaturedAnalysisConfiguration` 新增 `thinking` 字段，`title` 改为按实际配置动态生成（`name · thinking · processing`），不再写死 `Low`。
  - `AnalysisConfigurations.selection(_:)` 增加路由匹配，防止不同端点错配；`processingModes` 与 `AppSettings.analysisProcessing` 改用模型能力表。
- `StealthApp/Sources/Stealth/Settings/AnalysisPerformanceCard.swift`
  - 支持展示解耦后的 `AnalysisPerformanceSample` 公开快照与来源口径，未匹配时显示「暂无同配置数据」并保留已核实价格；DeepSeek 下方补充高峰价提示并在详情弹窗同时列出低峰／高峰原始报价。
- `StealthApp/Sources/Stealth/Onboarding/OnboardingAnswerConfiguration.swift`
  - 最小化补上模型迁移提示（选中 `kimi-k2.6` 时显示停服迁移提示，不改页面布局结构）。

### 新增与更新测试
- `StealthApp/Tests/AnalysisSelectionTests.swift`
  - 更新 `testCatalogModelsAndEveryReasoningModeUseCorrectWireParameters` 覆盖全部 14 款模型及其所有合法档位的 wire payload（验证 `qwen4-max` 保留 `high`、`kimi-k3.1-pro` / `highspeed` 不发 `thinking` 开关）。
  - 更新 `testOfficialPricesConvertAmountsAndStayScopedToRegions` 与 `testAll58ConfigurationsRoundTripAndBuildMatchingRequests` 适配价格与配置表解耦及 `qwen-intl` 2026-11-28 USD 报价。
  - 新增 `testV214NewModelsCapabilitiesPricingAndRouteMatching`：覆盖 `qwen4-max` 档位归一化、DeepSeek 1017 显示名与峰谷价、`gpt-6.2-sol` / `gpt-6.1-terra` Fast 报价与 AA v3 匹配、跨路由不借用样本、未测模型返回 `nil` 同时保留价格、K2.6 迁移提示与 `FeaturedAnalysisConfiguration.title` 动态生成。
  - 新增 `testSavedLegacySettingsDecodeAndPreserveModelsEffortsAndEndpoints`：覆盖旧设置 JSON 解码，确保已保存模型 ID、档位、端点、处理档位与自定义 ID 原样保留。

### 验证命令输出摘要
- `bash StealthApp/scripts/test-core.sh`：通过（99 deterministic checks passed，0 失败）
- `bash StealthApp/scripts/test-laya-trigger.sh`：通过（32 checks passed，0 失败）
- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-214.noindex test`：通过（Executed 381 tests, with 26 tests skipped and 0 failures，`TEST SUCCEEDED`）

### 与报告不一致或暂不处理的地方
- **默认推荐保持不变**：遵循计划第 1 批要求，OpenAI 默认推荐仍为 `gpt-6-sol`（Low / Standard），Kimi 默认推荐仍为 `kimi-k2.6`（Off），新型号仅开放手动选用，待后续跑分后由用户决定切换时机。
- **GPT-6 Luna 默认推荐思考档位**：报告建议保留 Luna Off 给高频短问答；现有仓库代码与多条既有测试（`testFastSelectionControlsWireTierPricingAndReferenceData`、`testProviderSwitchRestoresEffortAndModelChangeResetsIt`）约定 `gpt-6-luna` 切换时的默认档位为 `low`。第 1 批为保持向后兼容与保守原则未改动旧模型默认档位，已在能力表中完整保留 `disabled`（Off）供手动选用。
- **GPT-6.2 Astra**：报告明确标注“本轮可留给自定义 ID 或进阶选择”，本批未加入内置菜单，用户仍可通过自定义 API Model ID 使用。
- **GLM-5.4**：按报告说明通用按量 API 尚未开放，本批不预填未公开报价或端点。
- **汇率快照**：继续沿用现有 ECB `2026-10-09` 快照并在展示时注明汇率日期，避免引入未核对的新汇率数字。

---

## 第 2 批：Anthropic（Claude）原生接入（逻辑层与最小入口）

### 改动文件与要点
- `StealthApp/Sources/Stealth/Providers/AnthropicMessagesProvider.swift`（新增）并注册至 `StealthApp/LiveCopilot.xcodeproj/project.pbxproj`
  - 原生直连 `POST https://api.anthropic.com/v1/messages`，发送 `Authorization: Bearer <key>`、`anthropic-version: 2026-10-21`、`Content-Type: application/json`。
  - 复用 `HTTPTransport` 与 `ServerSentEvents`。字段映射：`instructions -> system`、`input -> messages[0]`（`role: "user"`）、`stream: true`、`max_tokens: 4096`（会话标题为 `1024`，对齐 P1-17）；已知 Claude 模型发送 `thinking: {"type": "adaptive"}` 与 `output_config: {"effort": ...}`，省略采样参数（不发 `temperature`/`top_p`/`top_k`）；未收录自定义模型不发思考参数。
  - 流式事件处理：`message_start` 记为 `.firstServiceEvent`；`thinking` / `redacted_thinking` 内容块或 `thinking_delta` 记为 `.reasoningStarted` 且绝不输出思考文本；仅非空 `text_delta` 输出正文；跳过 `ping`、`content_block_stop` 及未知事件；仅当收到 `message_stop`、允许的终止原因（`end_turn` / `stop_sequence`）且存在非空正文时判成功。
  - `max_tokens` 截断、提前 EOF、HTTP 200 内 SSE `error` 均保留已输出的部分正文并抛出明确错误；消费者取消时将取消传播至底层 `HTTPTransport` 任务。
- `StealthApp/Sources/Stealth/Core/AppPreferences.swift` & `StealthApp/Sources/Stealth/Core/Domain.swift` & `StealthApp/Sources/Stealth/Core/AnalysisPresets.swift`
  - 新增 `ReasoningService.anthropic` 与独立 Keychain 凭据引用 `CredentialReference.anthropic`（service: `LiveCopilot-Reasoning-Anthropic`，account: 当前用户名，绝不复用 Live / OpenAI Key）。
  - `AppSettings` 新增 `anthropicModel`（默认 `claude-sonnet-5-5`）与 `anthropicEffort`（默认 `low`），兼容旧版 JSON 缺省解码。
- `StealthApp/Sources/Stealth/Core/AnalysisModelCatalog.swift`、`AnalysisPricing.swift`、`AnalysisPerformance.swift`、`AnalysisConfigurations.swift`
  - 新增首发 3 款 Claude 模型：`claude-sonnet-5-5`（Low，推荐）、`claude-haiku-5-5`（Low，经济推荐）、`claude-opus-5-5`（Medium，仅手动选用）。
  - 补充 2026-11-28 核对价格（Sonnet USD 2/10、Haiku USD 0.10/0.50 [≤100K]、Opus USD 4/20）与 AA Performance v3 公开快照（明确标注为公开快照，非本机实测）。
- `StealthApp/Sources/Stealth/Core/ServiceHTTPFailure.swift`、`Providers/OpenAIHTTP.swift`、`Onboarding/OnboardingAnalysisChoice.swift`、`Stores/TranscriptTranslationStore.swift`
  - 新增 `.overloaded`（529 / `overloaded_error`）并区分 401（`.authentication`）、403（`.permission`）、404（`.model`）、429（`.rateLimit`）、529（`.overloaded`）。
  - `ServiceHTTPFailure` 仅记录安全分类、HTTP 状态码、错误类型与 `requestID`（来自 `request-id` / `x-request-id` 响应头或 SSE `request_id`），`diagnosticSummary` 与日志绝不记录请求正文、回答原文或密钥。
- `StealthApp/Sources/Stealth/Providers/ChatCompletionsProvider.swift`、`Onboarding/OnboardingAnswerConfiguration.swift`、`Settings/SettingsReadiness.swift`、`Settings/SettingsCredentials.swift`、`Support/AnalysisProviderBrand.swift`、`Resources/ProviderLogos/Anthropic.svg`
  - `ReasoningProviderFactory.make` 分派 `.anthropic` 到 `AnthropicMessagesProvider`。
  - 界面仅加最小服务商入口（Provider Picker 中的 `Anthropic (Claude)`）、就绪提示、连接指纹字段与品牌图标资源。

### 新增与更新测试
- `StealthApp/Tests/AnalysisSelectionTests.swift`
  - 扩展 `testCatalogModelsAndEveryReasoningModeUseCorrectWireParameters` 与 `testUnknownModelAndLegacyIllegalEffortCannotLeakReasoningParameters` 覆盖全部 17 款模型（含 3 款 Claude）与未知自定义模型。
  - 新增 `testAnthropicRequestMappingCredentialsAndLaunchCatalog`：覆盖请求头、字段映射、无采样参数、独立 `CredentialReference.anthropic`、不继承 Live Key、Sonnet/Haiku 推荐与 Opus 手动选用。
  - 新增 `testAnthropicSSEStreamingTruncationErrorsAndCancellation`：使用离线 SSE fixture 覆盖 `message_start`/`thinking_delta`/`ping`/未知事件/空 `text_delta`/正常完成、`AnalysisConnectionProbe`、`max_tokens` 截断保留部分正文、提前 EOF 保留部分正文、SSE `error`（含 `request_id` 且不泄露密钥/原文）、空流失败、401/403/404/429/529 错误区分与流取消传播。
- `StealthApp/Tests/HistoryTests.swift`
  - 扩展 `testNamingUsesLightweightThinkingAndRoomyTitleCap`：覆盖 Claude 走 `AppCoordinator.lightweightThinking`（`claude-opus-5-5` 从 `xhigh` 降档至 `low`）及标题上限 `max_tokens == 1024`。
- `StealthApp/Tests/CoreChecks.swift`
  - 扩展全服务商路由与凭据隔离检查，加入 Anthropic 原生 SSE fixture 及 `anthropic-version` / `output_config.effort` 校验。

### 验证命令输出摘要
- `bash StealthApp/scripts/test-core.sh`：通过（100 deterministic checks passed，0 失败）
- `bash StealthApp/scripts/test-laya-trigger.sh`：通过（32 checks passed，0 失败）
- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-214.noindex test`：通过（Executed 383 tests, with 26 tests skipped and 0 failures，`TEST SUCCEEDED`）

### 与报告不一致或暂不处理的地方
- **Haiku `disabled` 与 Sonnet `between_tools`**：报告指出这两项“可以单独试……两种设置需独立测速”。本批首发统一走标准 `thinking: {"type": "adaptive"}` + `output_config.effort`（`low`/`medium`/`high`/`xhigh`），未提前开放未实测的特殊思考变体。
- **多 Workspace ID 头**：报告提及多 workspace key 需按规则传 workspace ID；首期保持单 API Key 最小直连路径，暂不增加自定义 workspace ID 输入框（避免在第 3 批重构前改动页面结构）。
- **Anthropic 品牌图标**：新增矢量 SVG `Resources/ProviderLogos/Anthropic.svg` 以满足 `OnboardingTests.testProviderBrandAssetsAreBundledAndCustomEndpointHasNoVendorLogo` 对所有内置服务商图标的打包校验。

---

## 第 3 批：「分析与回答」页面现状审计与重构方案（未改页面生产代码）

### 改动文件与要点
- `docs/V2_14_ANALYSIS_PAGE_REDESIGN.md`（新增）
  - 基于 `NSHostingView` 合成渲染的 7 张现状截图（中英文 × `860×920` 最小宽度与 `1080×920` 宽屏 × OpenAI / Anthropic Claude 未配置态 / Kimi K2.6 停服与连接错误态），完成 6 个维度的现状布局与交互审计。
  - 给出遵循 `Support/DesignSystem.swift`（`LC.*`）的新页面结构线框、分组服务商与模型选择交互流程、价格/性能卡凹槽布局、推荐与迁移状态去歧义方案、错误 `lcCallout` 强化方案、组件复用/新建清单，以及 4 项待用户确认的决策点。
- `docs/assets/v2_14_analysis_audit/*.png`（新增 7 张合成现状截图）
- `StealthApp/Tests/AnalysisSelectionTests.swift`
  - 新增门控测试 `testRenderAnalysisSettingsPageAudit`（`LIVECOPILOT_UI_ACCEPTANCE` 启用时渲染当前「分析与回答」设置页合成截图；常规测试下自动跳过，不改动任何页面生产代码）。

### 验证命令输出摘要
- `LIVECOPILOT_UI_ACCEPTANCE=... xcodebuild ... -only-testing:LiveCopilotTests/AnalysisSelectionTests/testRenderAnalysisSettingsPageAudit test`：通过，产出 7 张合成 PNG 截图。
- `bash StealthApp/scripts/test-core.sh`：通过（100 deterministic checks passed，0 失败）
- `bash StealthApp/scripts/test-laya-trigger.sh`：通过（32 checks passed，0 失败）
- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-214.noindex test`：通过（Executed 384 tests, with 27 tests skipped and 0 failures，`TEST SUCCEEDED`）

### 当前状态
- 按计划要求停在第 3 批完成节点，**未改动任何页面重构代码，未开始第 4 批**，等待用户审阅 `docs/V2_14_ANALYSIS_PAGE_REDESIGN.md` 并确认重构方案。

---

## 第 4 批：按确认方案实现「分析与回答」设置页与 Onboarding 对齐

### 改动文件与要点
- `StealthApp/Sources/Stealth/Core/AnalysisModelCatalog.swift` & `StealthApp/Sources/Stealth/Core/AnalysisPresets.swift`
  - 为 `AnalysisModel` 增加 `migrationTargetModelID`（`kimi-k2.6 -> kimi-k3.1-pro`）；为 `ReasoningService` 增加 `usesOpenSourceThinkingCaveat` 与 `regionOptions`（覆盖 Qwen 北京/新加坡、GLM 国内/Z.ai、Kimi `.cn`/`.ai`）。
  - `AppSettings` 新增 `selectedAnalysisRegion`、`selectAnalysisRegion(_:)`（保持模型与思考档位不变，自动按端点隔离 Keychain 凭据与报价/性能路由）及 `migrateDeprecatedAnalysisModel()`（一键迁移至 `kimi-k3.1-pro` 并保留端点和凭据）。
- `StealthApp/Sources/Stealth/Onboarding/OnboardingAnswerConfiguration.swift`
  - 新增带品牌图标的分组服务商选择器 `AnalysisProviderMenu`（主流直连：OpenAI / Anthropic (Claude)；中文与多语服务：DeepSeek / Qwen / GLM · Zhipu / Kimi · Moonshot；自定义：自定义兼容接口）。
  - 服务商下方固定展示服务商定位说明（Anthropic 显式告知发送的转写与检索片段由 Anthropic 处理）；OpenAI 的「与语音识别共用 OpenAI 密钥」开关独立成行，消除 860 pt 最小宽度下的挤压。
  - 去除重复的蓝色「当前配置」行；推荐态展示静态 `LCPill`（命中停服提示的 K2.6 自动抑制绿色推荐徽章避免矛盾），偏离推荐态展示次级按钮「恢复推荐配置 / Restore recommended」。
  - 模型二级菜单文案改为中性的「更多模型（手动选用）/ More models (manual)」；按需展示 OpenAI 处理速度或 Qwen/GLM/Kimi 区域端点切换；K2.6 停服提示采用 `lcCallout(.warning)` 并附「切换至 Kimi K3.1 Pro」快捷迁移按钮；`API Model ID` 收入折叠区 `DisclosureGroup`（自定义 ID 时自动展开）。
  - 设置页内以 `lcWell` 凹槽承载 `AnalysisMetrics`；`OnboardingAnswerRecommendations` 改为直接遍历 `AnalysisConfigurations.featured`（动态 `title`），与设置页保持同一数据源。
- `StealthApp/Sources/Stealth/Settings/AnalysisPerformanceCard.swift`
  - 三列指标改为等宽自适应 `HStack`（兼顾 860 pt 最小宽与 1080 pt 宽屏均衡排版，窄宽自动折行）；来源行明确标注「公开快照 / Public snapshot」；底部说明按是否属于开启思考的开源模型条件化展示，不再对 OpenAI / Anthropic 显示开源思考提示。
- `StealthApp/Sources/Stealth/Settings/SettingsCredentials.swift` & `StealthApp/Sources/Stealth/Settings/SettingsView+Services.swift`
  - 「回答模型」卡片头部接入 `readiness[.answers].badge`；「API Key 与连接测试」卡片头部增加动态状态徽章（测试中 / 连接失败 / 已验证 / 已保存 / 未配置）。
  - 设置页连接失败改用 `lcCallout(.warning)` 独立横幅展示错误标题与详情（覆盖 401/403/404/429/529/网络/超时），未配置时增加明确引导文案，底部重复说明合并为单段。
- `docs/assets/v2_14_analysis_after/*.png`（新增 11 张改版后合成截图）
  - 覆盖中英文 × `860×920` / `1080×920` × OpenAI / Anthropic (Claude) 未配置态 / Qwen 区域端点 / Kimi K2.6 停服与连接失败态 + Onboarding（`1040×680`），已逐张视觉核对零溢出、无截断。

### 新增与更新测试
- `StealthApp/Tests/AnalysisSelectionTests.swift`
  - 新增 `testRegionEndpointSwitchingAndOneClickKimiMigration`：验证 Qwen / GLM / Kimi 国内与国际端点切换保持模型与档位不变、隔离 Keychain 凭据、自动切换定价/性能路由、保留未知自定义代理端点，以及 K2.6 一键迁移至 `kimi-k3.1-pro`（Low）且不改变端点与凭据。
  - 扩展 `testRenderAnalysisSettingsPageAudit`（`LIVECOPILOT_UI_ACCEPTANCE` 门控）：断言所有渲染视图 `bounds.size == size` 零溢出，新增 Qwen 区域端点与 Onboarding 推荐卡合成截图。

### 验证命令输出摘要
- `LIVECOPILOT_UI_ACCEPTANCE=.../docs/assets/v2_14_analysis_after xcodebuild ... -only-testing:LiveCopilotTests/AnalysisSelectionTests/testRenderAnalysisSettingsPageAudit -only-testing:LiveCopilotTests/AnalysisSelectionTests/testRegionEndpointSwitchingAndOneClickKimiMigration test`：2/2 passed，产出 11 张合成对比截图且零溢出。
- `bash StealthApp/scripts/test-core.sh`：通过（100 deterministic checks passed，0 失败）
- `bash StealthApp/scripts/test-laya-trigger.sh`：通过（32 checks passed，0 失败）
- `env -u OPENAI_API_KEY xcodebuild -project StealthApp/LiveCopilot.xcodeproj -scheme LiveCopilot -derivedDataPath /tmp/lc-214.noindex test`：通过（Executed 385 tests, with 27 tests skipped and 0 failures，`TEST SUCCEEDED`）

### 前后对比截图目录
- 改版前（第 3 批）：`docs/assets/v2_14_analysis_audit/`（7 张）
- 改版后（第 4 批）：`docs/assets/v2_14_analysis_after/`（11 张，含 Qwen 区域端点与 Onboarding 推荐卡）
