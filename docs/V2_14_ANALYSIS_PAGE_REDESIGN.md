# LiveCopilot 2.14「分析与回答」设置页现状审计与重构方案

> **状态**：方案已确认，第 4 批实现已完成（见 `docs/V2_14_PROGRESS.md` 与 `docs/assets/v2_14_analysis_after/` 前后对比截图）  
> **依据**：`docs/V2_14_ANALYSIS_PAGE_AND_MODELS_PLAN.md`、第 1–2 批已落地的数据层与 Anthropic 接入代码、现有设计系统 `StealthApp/Sources/Stealth/Support/DesignSystem.swift`（`LC.*`）  
> **数据声明**：本文及截图中的所有性能数据均为公开快照（Artificial Analysis / 社区参考），非 LiveCopilot 本机实测；截图全部基于 `mock` 合成状态生成，不含任何真实密钥、录音或个人文档。

---

## 一、现状截图清单（`NSHostingView` 合成渲染）

通过 `AnalysisSelectionTests.testRenderAnalysisSettingsPageAudit`（`LIVECOPILOT_UI_ACCEPTANCE` 门控）在浅色模式下渲染当前「服务 → 分析与回答」页面，覆盖中英文、最小窗口宽度（`860×920`，内容区约 `596 pt`）与宽屏（`1080×920`，内容区约 `816 pt`），以及新增 Anthropic (Claude) 未配置态和 Kimi 报错 + 停服提示态：

| 截图文件 | 语言 | 窗口尺寸 | 场景状态 |
|---|---|---|---|
| [settings-analysis-zh-860.png](assets/v2_14_analysis_audit/settings-analysis-zh-860.png) | 简体中文 | 860×920（最小宽） | OpenAI 默认推荐（GPT-6 Sol · Low · Standard） |
| [settings-analysis-zh-1080.png](assets/v2_14_analysis_audit/settings-analysis-zh-1080.png) | 简体中文 | 1080×920（宽屏） | OpenAI 默认推荐 |
| [settings-analysis-en-860.png](assets/v2_14_analysis_audit/settings-analysis-en-860.png) | English | 860×920（最小宽） | OpenAI 默认推荐 |
| [settings-analysis-en-1080.png](assets/v2_14_analysis_audit/settings-analysis-en-1080.png) | English | 1080×920（宽屏） | OpenAI 默认推荐 |
| [settings-analysis-zh-claude-860.png](assets/v2_14_analysis_audit/settings-analysis-zh-claude-860.png) | 简体中文 | 860×920（最小宽） | Anthropic (Claude) Sonnet 5.5，未保存密钥 |
| [settings-analysis-en-claude-860.png](assets/v2_14_analysis_audit/settings-analysis-en-claude-860.png) | English | 860×920（最小宽） | Anthropic (Claude) Sonnet 5.5，未保存密钥 |
| [settings-analysis-zh-kimi-error-860.png](assets/v2_14_analysis_audit/settings-analysis-zh-kimi-error-860.png) | 简体中文 | 860×920（最小宽） | Kimi K2.6 停服提示 + 连接测试失败状态 |

---

## 二、现状布局与交互问题审计

结合上述 7 张实际渲染截图与源码（`SettingsView+Services.swift`、`OnboardingAnswerConfiguration.swift`、`AnalysisPerformanceCard.swift`、`SettingsCredentials.swift`），梳理出以下 6 类问题：

### 1. 信息层级冗杂与重复
- **「回答模型」卡片垂直堆叠 7 层异构内容**：服务商行 → 蓝色当前配置摘要 → 模型/推理/速度下拉 → `API Model ID` 文本框 → 分隔线 → 3 项指标 → 来源与免责声明。主卡片高度超过 `360 pt`，打开页面后「回答风格」几乎完全被推到首屏之外。
- **配置信息重复表达**：蓝色行 `当前配置 · GPT-6 Sol / Low · Standard` 与正下方的 `模型: GPT-6 Sol`、`推理深度: Low`、`速度: Standard` 及 `API Model ID: gpt-6-sol` 重复展示同一状态，反而分散视线。
- **进阶字段常驻主路径**：`API Model ID` 文本框对绝大多数选用内置模型的用户无操作需求，却固定占据一行主表单空间。

### 2. 服务商与模型的选择流程
- **OpenAI 顶行在 860 pt 最小宽度下过度拥挤**：`AI 服务商 [OpenAI ⌄]` + `已应用推荐配置` + `与语音识别共用 OpenAI 密钥` 挤在同一 `HStack` 中，中文和英文在 860 pt 下右侧均接近贴边，后续若文案变化或系统字号略大即有截断/溢出风险。
- **新增 Claude 后的 7 项平铺服务商菜单**：当前 `Picker` 将 `OpenAI`、`Anthropic (Claude)`、`DeepSeek`、`Qwen`、`GLM`、`Kimi`、`自定义兼容接口` 扁平列出，缺少图标、定位标签和分组（直连主流 / 中文常用 / 自定义），用户难以在 7 家之间快速做选择。
- **区域端点配置缺失**：`Qwen`（北京 / 新加坡国际）、`GLM`（国内 / Z.ai 国际）、`Kimi`（中国 / 国际）在模型目录和定价层均区分了国内与国际路由，但当前设置页直接使用 `OnboardingAnswerConfiguration(settingsStyle: true)`，界面上**没有暴露端点/地区切换入口**，用户只能通过修改配置文件或自定义接口切区。
- **Anthropic 显式数据提示缺失**：报告要求设置页明确告知选择 Anthropic 后，发送的转写和相关知识片段将由 Anthropic 处理，当前界面仅有一行普通 tag，没有显式说明。

### 3. 价格与性能卡的位置与语义
- **裸嵌在表单卡片底部**：`AnalysisMetrics` 仅通过一条细 `Divider` 挂在「回答模型」卡片底部，没有使用设计系统的 `lcWell()` 凹槽或独立层次，表单控件与参考指标视觉边界模糊。
- **免责声明与当前服务商不匹配**：底部固定显示「开源模型开启思考后，回答文字可能明显晚于首 Token…」，即使选中闭源的 OpenAI 或 Anthropic (Claude) 仍然出现（见 `settings-analysis-zh-claude-860.png`）。
- **宽屏（1080 pt）对齐失衡**：3 列指标在 1080 pt 下全部靠左堆叠，右侧出现近 300 pt 空白，而「数据与计费说明」链接贴在最右端，阅读跨度过大。

### 4. 推荐与「已应用」状态
- **胶囊形态引发交互误解**：处于推荐态时显示绿色胶囊「✓ 已应用推荐配置」，样式与可点击按钮几乎一致，但点击无任何反馈。
- **与 K2.6 停服提示冲突**：在 `settings-analysis-zh-kimi-error-860.png` 中，上方绿色「✓ 已应用推荐配置」与下方橙色「Kimi K2 系列计划于 2026 年 12 月底停服，建议迁移至 Kimi K3.1 Pro」同时出现，信号矛盾，且缺少一键切换至 `Kimi K3.1 Pro` 的快捷操作。

### 5. 错误与未配置状态
- **卡片头部缺少统一就绪徽章**：同属「服务」页的「知识库索引」卡片在右上角展示了 `readiness[.knowledge].badge`（就绪 / 待配置），而「回答模型」和「API Key」卡片头部没有任何状态徽章。
- **连接错误可视化偏弱**：在 `settings-analysis-zh-kimi-error-860.png` 中，「网络异常」仅作为按钮行内的小图标文字出现，错误详情以普通灰色 `caption` 混在两段常驻说明上方，辨识度不足。
- **未配置态引导平淡**：在 `settings-analysis-zh-claude-860.png` 中，未配置密钥时仅展示默认输入框和灰显按钮，没有明确指出「完成密钥保存并测试连接后即可用于实时回答」。

### 6. 与 Onboarding 推荐卡的一致性
- `OnboardingAnswerRecommendations` 目前硬编码了 4 条旧推荐（如 `GPT-6 Sol · Low · Fast`、`DeepSeek Flash · Low · Standard`），未读取统一配置数据源，与设置页的推荐体系割裂。

---

## 三、重构方案

遵循 `Support/DesignSystem.swift`（`LC.Space`、`LC.Radius`、`LC.Typo`、`LC.Tone`、`LCSettingsCard`、`LCSettingsRow`、`lcWell`、`lcCallout`、`LCPill`），在不改变页面顶部 `LCSegmented` 导航与不改动语音/触发/知识库页面的前提下，将「分析与回答」重构为 **3 张职责清晰的卡片**。

### 1. 新页面结构（线框）

```text
┌─────────────────────────────────────────────────────────────────────────┐
│ [✨ 回答模型]                                     [● 就绪 / 待配置] 徽章 │
│ 生成回答所用的服务商与模型                                               │
├─────────────────────────────────────────────────────────────────────────┤
│ 服务商   [ (Logo) Anthropic (Claude) ⌄ ]      [恢复推荐配置] (非推荐态)  │
│          直连 Anthropic 原生 Messages，发送的转写与知识片段由其处理      │
│          (仅 OpenAI 时另起一行或右对齐) [☐ 与语音识别共用 OpenAI 密钥]   │
│                                                                         │
│ ┌─ 模型与参数（标准双列/自适应行，860pt 下不挤压）─────────────────────┐ │
│ │ 模型       [ Claude Sonnet 5.5 ⌄ ]     推理深度  [ Low ⌄ ]           │ │
│ │ (OpenAI 时) 处理速度 [ Standard ⌄ ]    (Qwen/GLM/Kimi 时) 区域 [国内⌄]│ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│ [⚠ Kimi K2.6 停服迁移 Callout（仅命中 deprecationNotice 时显示）        │
│    Kimi K2 系列计划于 2026 年 12 月底停服。      [切换至 Kimi K3.1 Pro] ]│
│                                                                         │
│ ┌─ 公开快照与参考价格（lcWell 凹槽，三列等宽自适应）──────────────────┐ │
│ │  参考首 Token 延迟      参考生成速度         API 价格 / 每 100 万 Token│ │
│ │  3.6 s 🐢              136 tok/s 🚀        输入 ¥13.38  输出 ¥66.92  │ │
│ │  (DeepSeek 附低峰/高峰说明；未测配置显示「暂无同配置数据」并保留价格) │ │
│ │  Artificial Analysis (v3) · 2026-11-28（公开快照）  [数据与计费说明]  │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│                                                                         │
│ ▸ 高级：自定义 API Model ID（默认折叠；自定义 ID 时自动展开）            │
│   API Model ID  [ claude-sonnet-5-5          ]  路由至指定模型 ID       │
└─────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────┐
│ [🔑 API Key 与连接测试]                          [● 已验证 / 未配置]     │
├─────────────────────────────────────────────────────────────────────────┤
│ [✓ / 🔑 状态行：已保存密钥 •••••••• / 尚未配置 Anthropic API Key]       │
│ (未配置或更换时) [ 输入 API Key，仅保存至本机钥匙串                   ] │
│ [ 保存到钥匙串 / 更换密钥… ]  [ 检测密钥 ]  [ 测试连接（主色调）]  [移除]│
│                                                                         │
│ ┌─ lcCallout(.warning)（仅连接失败时出现）────────────────────────────┐ │
│ │ ⚠ 服务暂时过载（529）                                                │ │
│ │   服务暂时过载，请稍等片刻后重试。（错误类型与原因清晰分层）          │ │
│ └─────────────────────────────────────────────────────────────────────┘ │
│ 密钥仅存本机 macOS 钥匙串，各服务商独立隔离；测试仅发短示例问题。        │
└─────────────────────────────────────────────────────────────────────────┘

┌─────────────────────────────────────────────────────────────────────────┐
│ [💬 回答风格]                                                           │
│ 逐句附译文（保持现有开关与多语种 Chip 交互）                             │
│ 个性化额外提示词（保持现有编辑器与保存按钮）                             │
└─────────────────────────────────────────────────────────────────────────┘
```

### 2. 关键交互与细节设计

1. **服务商选择器分组与品牌识别**：
   - 使用带 `Section` 分组的原生 `Menu` / `Picker`（macOS 原生外观，零溢出风险），每项带 `AnalysisProviderLogo`（16 pt）：
     - 分组 1「主流直连 / Direct APIs」：`OpenAI`、`Anthropic (Claude)`
     - 分组 2「中文与多语服务 / Regional & Multilingual」：`DeepSeek`、`Qwen`、`GLM · Zhipu`、`Kimi · Moonshot`
     - 分组 3「自定义 / Custom」：`自定义兼容接口 / OpenAI-compatible`
   - 服务商下方固定一行 `caption` 简述该服务商定位；选中 **Anthropic (Claude)** 时明确提示「发送的转写与相关知识片段将由 Anthropic 处理」。
   - OpenAI 的「与语音识别共用 OpenAI 密钥」开关从拥挤的服务商同行中独立为一行紧凑 `LCSettingsRow`（或置于服务商行下方），彻底解决 860 pt 最小宽度下的挤压问题。

2. **推荐与「已应用」状态去歧义**：
   - 取消常驻绿色可点胶囊，改为：
     - **处于推荐配置时**：在卡片右上角或模型行旁显示静态状态文字/中性徽章（如 `LCPill(text: "推荐配置", tone: .success)`），不表现为按钮；若命中 `deprecationNotice`（如 K2.6），不显示绿色推荐徽章，改为直接展示橙色迁移 `lcCallout(.warning)` 与「切换至 Kimi K3.1 Pro」操作按钮。
     - **偏离推荐配置时**：显示轻量次级按钮「恢复推荐配置 / Restore recommended」，点击一键恢复当前服务商推荐模型与档位。

3. **模型、推理深度、速度与区域端点**：
   - 使用 `LCSettingsRow` 或自适应 2×2 `Grid` 排布：
     - 第 1 行：`模型`（内置模型菜单，保留推荐与「其他（手动选用）」分组，文案由略带否定的「其他（不推荐）」调整为更准确的「更多模型（手动选用）/ More models (manual)」，避免刚加入的 `GPT-6.2 Sol`、`GPT-6.1 Terra`、`Qwen4 Max`、`Kimi K3.1 Pro`、`Claude Opus 5.5` 被贴上“不推荐”负面标签） + `推理深度`
     - 第 2 行（按需显示）：OpenAI 显示 `处理速度`（Standard / Fast）；Qwen / GLM / Kimi 显示 `服务区域`（中国大陆 / 国际，直接更新对应 `presetConnection.baseURL` 并保持凭据按端点隔离）。
   - `API Model ID` 收入可折叠的 `DisclosureGroup("高级：自定义 API Model ID")`，当用户输入的 ID 不在内置目录中时默认展开，避免隐藏已保存的自定义 ID。

4. **价格与性能卡（`AnalysisMetrics`）**：
   - 在设置页中以 `lcWell(radius: LC.Radius.control + 2)` 凹槽承载，三列指标采用等权 `frame(maxWidth: .infinity, alignment: .leading)`，消除 1080 pt 宽屏右侧空洞。
   - 明确在来源行标注「公开快照 / Public snapshot」（绝不写成「本机实测」）。
   - 条件化底部说明：仅当当前服务商为开源思考模型（DeepSeek / Qwen / GLM / Kimi）且思考非 Off 时显示“开启思考后首字可能晚于首 Token”提示；对 OpenAI / Anthropic 显示简洁的“实际速度受网络、地区与上下文长度影响”。
   - DeepSeek 保持低峰/高峰双价展示；未测配置清晰展示「暂无同配置数据」并完整保留已核实价格。

5. **错误与未配置状态强化**：
   - 卡片右上角接入 `readiness[.answers].badge(language)`（与「知识库索引」卡片完全统一）。
   - `CredentialEditor` 在 `analysisLayout` 下：连接失败时将错误标题 + 详情（覆盖 401/403/404/429/529/网络/超时）放入 `lcCallout(.warning)` 横幅，替代原本挤在按钮行里的弱提示；未配置密钥时在状态行清晰说明「保存该服务商的 API Key 后即可测试连接并生成回答」。

6. **Onboarding 推荐卡对齐**：
   - 让 `OnboardingAnswerRecommendations` 直接遍历 `AnalysisConfigurations.featured`（使用第 1 批已改为动态拼接的 `item.title`），确保 Onboarding 与设置页的推荐文案、标签和品牌图标统一。

---

## 四、组件复用与新建清单

| 组件 / 文件 | 策略 | 职责与改动说明 |
|---|---|---|
| `Support/DesignSystem.swift`（`LCSettingsCard`、`LCSettingsRow`、`lcWell`、`lcCallout`、`LCPill`） | **直接复用** | 严格沿用现有 token、圆角、间距与浅/深色适配，不引入新色值或硬编码透明度 |
| `Support/AnalysisProviderBrand.swift`（`AnalysisProviderLogo`） | **直接复用** | 服务商选择器与 Onboarding 推荐卡共用品牌图标（含第 2 批新增的 `Anthropic.svg`） |
| `Settings/SettingsReadiness.swift` | **直接复用** | 为「回答模型」卡片头部提供与「知识库索引」一致的 `readiness[.answers].badge` |
| `Settings/AnalysisPerformanceCard.swift`（`AnalysisMetrics`） | **增量改造** | 三列等宽自适应（860/1080 pt 均衡）、明确“公开快照”标识、按服务商条件化思考提示文案 |
| `Onboarding/OnboardingAnswerConfiguration.swift` | **拆分重构** | 抽取共享子视图：分组服务商选择器、`AnalysisModelControls`（含区域端点与折叠式自定义 Model ID）、迁移提示 Callout；保持 Onboarding（紧凑步骤卡）与 Settings（标准 `LCSettingsCard`）共用同一套状态绑定 |
| `Settings/SettingsCredentials.swift`（`CredentialEditor`） | **增量改造** | `analysisLayout` 下错误状态改用 `lcCallout(.warning)` 独立横幅、卡片头部支持状态徽章、精简重复说明文案 |
| `Settings/SettingsView+Services.swift` | **轻量适配** | 保持 `analysisService` 3 卡结构与「回答风格」卡片不变，接入重构后的配置与凭据卡片 |
| `Onboarding/OnboardingAnswerRecommendations` | **增量改造** | 改为消费 `AnalysisConfigurations.featured` 统一数据源，与设置页保持一致 |

---

## 五、最小窗口宽度与本地化保障

- **最小宽度 860 pt（内容区 596 pt）**：
  - 不再把 3 个带长文案的控件塞进同一行；服务商行、模型/推理行、速度/区域行均限制每行最多 2 个控件，并通过 `ViewThatFits` 或等宽 `Grid` 自动适配。
  - 所有说明与警告文字使用 `.fixedSize(horizontal: false, vertical: true)`，禁止水平截断。
- **中英文完整本地化**：
  - 所有新增/调整文案均通过 `ServiceGuide.text(en, zh, language)` 提供简体/繁体（自动经 `interfaceText` 转换）与英文双语版本，不遗留硬编码单语字符串。
- **第 4 批验收计划**：
  - 实现后复用 `testRenderAnalysisSettingsPageAudit` 重新生成前后对比截图（中英文 × 860/1080 × OpenAI/Claude/Kimi 错误态 + Onboarding 推荐卡），核对零溢出与视觉层级。

---

## 六、待确认事项（确认后再启动第 4 批）

1. **「更多模型」分组文案**：将现有二级菜单「其他（不推荐）/ Other (not recommended)」改为「更多模型（手动选用）/ More models (manual)」，让新加入的 `GPT-6.2 Sol`、`GPT-6.1 Terra`、`Qwen4 Max`、`Kimi K3.1 Pro`、`Claude Opus 5.5` 更中性地呈现，是否同意？
2. **自定义 `API Model ID` 默认折叠**：内置模型选中时将 `API Model ID` 收入「高级：自定义 API Model ID」折叠区，输入/已保存自定义 ID 时自动展开，是否同意？
3. **Qwen / GLM / Kimi 区域端点切换**：在设置页的模型参数区为这三家增加「服务区域（国内 / 国际）」下拉切换（切换后按端点隔离 Keychain 凭据并自动匹配对应币种报价），是否纳入第 4 批？
4. **Kimi K2.6 一键迁移按钮**：在 K2.6 停服提示 Callout 右侧增加「切换至 Kimi K3.1 Pro」按钮（保留当前端点和 Keychain 凭据，仅切换模型与推荐档位 `Low`），是否同意？
