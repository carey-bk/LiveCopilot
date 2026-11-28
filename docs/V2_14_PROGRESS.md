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
