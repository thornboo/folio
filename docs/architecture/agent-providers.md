# 选择模型和控制账单分享

[设计入口](README.md) · [本机整理](agent.md) · [确认与撤销](agent-actions.md) · [Swift 模块](agent-swift.md)

**默认只在本机整理。** 导入表格、启动、回到前台和本机核对都不会调用外部模型。选择 [AI 图片识别](agent-receipts.md)后，需要单独打开图片权限，并逐批确认发送。用户可以让服务商从有限的摘要里选出最值得先核对的一到三项。服务商拿不到读写账本的工具。实际金额、商户和操作说明由 folio 在本机补充，分类、关联、退款与撤销仍需原生界面确认。

点开[个人建议](agent-habits.md)时，folio 用本次排序对应的本机记录展示核对页或消费明细。未选中的选项、其他窗口和已经失效的结果不能复用。示例和连接测试不提供操作入口。分类习惯、规则草稿和处理结果不追加到请求里。

## 从手机开始

1. 进入「资产 → 设置 → AI 与隐私」。还没建账时，首页下方也有「AI 与隐私」。
2. 点「添加模型服务」。可以先填入预设，也能手动选协议、输入 HTTPS 地址、模型名称和 API Key。核对页面下方的**实际请求地址**后保存。这一步不会联网。
3. 进入保存的服务，选择「测试连接」查看固定的 JSON 测试，或选择「用虚构账单试用」查看虚构摘要。两者都需要单独点发送，均可能收费。试用成功不会开启个人账本权限。
4. 要分析自己的账本，打开「允许用于本账本」。初始只选核对类型和笔数。按需开放时间范围、匿名分组和金额档位。一次只允许一个服务。
5. 到「账单 → 账单整理 → AI 建议」，选「核对流水」或「关注消费」。可再次关闭可选字段。展开「查看发送原文」能检查这次使用的提示和输入。只有点「仅发送这一次」才会调用服务。没有待核对项目和近期小额消费时无需发送。
6. 如需给[财务提醒](agent-finance.md)排序，单独打开「允许分享财务提醒类型」。在「总览 → 财务分析 → AI 排序」选择本次要分享的至少两项提醒。可用提醒不足两项时，页面只显示本机分析。
7. 如需模型辅助[财务问答](agent-questions.md)，单独打开「允许分享问句关键词」。在「总览 → 问 folio」输入问题，点「AI」预览实际发送内容。点箭头则只查本机。[个性化试算](agent-planning.md)在本机完成，不提供外部关键词预览。
8. 如要[识别支付图片](agent-receipts.md)，另开「允许发送账单图片」。在「账单 → 导入 → 图片记账」检查遮挡和发送内容。勾选本批自动入账时还需单独指定账户、单笔和总额上限。
9. 在「AI 与隐私」点「停用外部账单分析」可撤销许可并保留配置。要移除本机密钥，进入相应服务点「删除服务与密钥」。如需废止服务商签发的密钥，还需到签发方撤销。

连接测试、虚构试用、个人建议、提醒排序、图片识别和 AI 辅助提问在确认发送后都会访问你选择的目标。Debug 另有离线的[示例账单和练习账本](agent-actions.md)。普通 Debug 和 Release 的「用虚构账单试用」都会请求所选的真实服务。隔离 UI 测试使用本机替身。

## 协议和地址

[地址处理](../../folio/Domain/Agent/ModelEndpoint.swift)保留自定义前缀。比如 `https://gateway.example/team/v1` 配合 Chat 会请求 `https://gateway.example/team/v1/chat/completions`。已填完整路径时不重复拼接。只填域名时使用下表的默认路径，填写网关前缀时需自行包含版本号。

| 选择 | 仅填域名时的路径 | 认证和响应 |
| --- | --- | --- |
| [DeepSeek](https://api-docs.deepseek.com/) 预设 | `https://api.deepseek.com/chat/completions` | OpenAI 兼容 Chat，预填 `deepseek-flash`，可手动修改。只对该官方主机追加关闭思考的参数 |
| [OpenAI 兼容 Chat Completions](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create/) | `/v1/chat/completions` | Bearer，仅读取最终助手消息。通用网关使用基础参数，OpenAI 官方使用 `max_completion_tokens` 和 `store: false` |
| [OpenAI Responses](https://developers.openai.com/api/reference/resources/responses/methods/create/) | `/v1/responses` | Bearer，要求 `completed` 和唯一最终文本，设置 `store: false` |
| [Anthropic Messages](https://platform.claude.com/docs/en/api/messages/create) | `/v1/messages` | `x-api-key` 和 `anthropic-version`，要求 `end_turn` |
| [Gemini generateContent](https://aistudio.google.com/api-reference/generate-content/generate-content) | `/v1beta/models/{模型名称}:generateContent` | `x-goog-api-key`，要求单个 `STOP` 候选。模型名可以带 `models/` 前缀 |

目前使用一次性、非流式 JSON 调用。其他预设只填地址和协议，模型名称按账号实际权限填写。服务需支持相应协议、系统提示和严格 JSON 输出。没有自动发现、候补服务、SDK 或自建代理。不同网关对版本和可选字段的支持可能不同。`store: false` 与服务商的日志、保留期限和训练政策是不同的控制项。购买或自建的网关也能看到密钥与发送内容，请自行核实目标的可信度。

## 一次会分享什么

| 数据 | 默认与限制 |
| --- | --- |
| 本次目标、临时编号、核对类型和笔数 | 授权后用于排序。类型包括待核实退款、疑似重复、疑似同额入账、待核对和小额消费。每份预览重新分配编号 |
| 相对时间 | 关闭。开启后仅为小额消费和分组加上「近 30 天」，不包含日期或交易时刻 |
| 匿名商户分组 | 关闭。开启后只列出现至少两次的前三组，按次数排列，不按金额排序。与小额消费有重叠，笔数不能相加 |
| 小额合计的金额档位 | 关闭。至少两笔才显示低于 30 元、30 元至不足 100 元、100 元及以上之一。单笔和分组没有金额档位 |
| 财务提醒类型 | 默认关闭，旧授权不包含该字段。单独许可后只用于提醒排序，只发送勾选类型和随机编号，连笔数都不带。类型本身可能透露资金压力 |
| 余额核对线索 | 默认关闭，旧授权不包含这项权限。本机找出可能漏记、重复、原单金额变化和两笔合计四类线索。至少有两种可区分的候选时，用户可选择把临时编号、线索类别和笔数发给模型排序。相同类别与笔数合并，账户、差额、时间、流水编号和原始凭证留在本机 |
| 问句关键词 | 默认关闭，只有在单次预览确认后，才会发出 1 至 6 个固定词语和通用问题选项。选项不随账本改变，模型只能返回一个编号。原句、对话和本机答案不会分享 |
| 图片识别 | 默认关闭。发送预览中的 JPEG 与固定提示，服务商会看到未遮挡的支付平台、精确金额、时间、商户和其他信息。本机识别的文字和去重摘要不随请求发送 |
| 账本摘要、提醒排序和提问不会附带的字段 | 账户、余额、卡号、支付平台、订单号、交易 ID、商户、备注、导入文件、精确日期和金额。没有自由输入的账单提示词 |

摘要仍可能暴露消费习惯。目标服务还会收到网络连接信息、模型名、认证头和协议参数。预览与实际请求共用同一份[结构化输入](../../folio/Domain/Agent/ModelPrompt.swift)。例如两笔小额消费和一项退款核对只授权相对时间后，允许传入下面这类虚构摘要。

```json
{"choices":[{"count":1,"id":"E8615BEA","topic":"refund"},{"count":2,"id":"53442AFE","topic":"small","window":"last_30_days"}],"goal":"reconcile"}
```

核对排序服务只能返回如 `{"picks":["E8615BEA","53442AFE"]}` 的排序。未提供的编号、重复编号、夹带额外指令、工具调用、截断、多候选和不合规内容会被拒绝。连接测试使用固定的 `ready`，与个人输入分开。图片识别只接受[限定的交易字段](../../folio/Domain/Import/ReceiptReading.swift)，由本机核验后交给导入流程。模型响应正文、思考内容、服务错误和网络调试信息不会作为账单内容、界面文案或下一轮提示。

## 设备、授权和用量

- [设备钥匙串](../../folio/Infrastructure/Agent/ModelKeychain.swift)保存至多八份配置与密钥、单个账本许可和全局月计数。使用 [解锁时仅限本机](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly) 的通用密码项，禁用同步。受文件保护且排除备份的 `ledger.sqlite.agent/ModelDevice` 只存随机定位符。账本和设备任务数据库都不含 API Key。丢失定位符后不会主动找回旧密钥。
- [配置更新](../../folio/Infrastructure/Agent/ModelVault.swift)会校验版本。编辑当前服务会撤销对它的账本许可。只有协议和最终 URL 都没变时，留空才可保留原密钥。修改 Gemini 模型名也会改变 URL。相同协议、地址和模型不能用不同密钥重复添加。
- [预览](../../folio/App/Agent/ModelSession.swift)有效期五分钟，限用一次。修改范围重新生成预览。切离前台、锁屏、隐藏金额、恢复或更新账本、重跑报告、切换服务和撤权都会使旧预览失效。不同窗口不能代发或查看彼此的结果。已经发出的内容无法收回，取消后不重试。恢复备份会重建账本绑定，保留本机服务和用量，必须重新授权。
- [发送](../../folio/Infrastructure/Agent/ModelTransport.swift)使用临时会话，仅允许 HTTPS POST，禁用 Cookie、共享凭据和缓存，拒绝跳转和额外认证挑战。请求与资源超时分别为 35 秒和 60 秒。响应上限 128 KiB，最终文本上限 16 KiB。不会把故障请求转发给其他服务。
- [用量计数](../../folio/Domain/Agent/ModelPreferences.swift)按北京时间自然月计算，所有服务合计默认最多 30 次，可在设置里更改。每次发送前先占一次，测试、超时、取消、用量未知也可能占用。连接测试和建议分别请求最多 512 和 1024 个输出 token。服务商报告的有效用量由本机累计，缺失或异常的用量按未知处理。当前只有次数上限，未设金额或总 token 硬上限，也不自动记入支出。费用请以服务商账单为准。

## 验收方式

- [地址](../../folioTests/Agent/ModelEndpointTests.swift)、[请求与响应](../../folioTests/Agent/ModelCodecTests.swift)、[传输](../../folioTests/Agent/ModelTransportTests.swift)和[四协议整条链路](../../folioTests/Agent/ModelIntegrationTests.swift)使用虚构凭据与本地响应，覆盖请求头、路径、重定向、取消、工具调用和不完整响应。
- [钥匙串和许可](../../folioTests/Agent/ModelVaultTests.swift)、[投影](../../folioTests/Agent/ModelPromptTests.swift)、[会话](../../folioTests/Agent/ModelSessionTests.swift)检查跨服务复用、授权收窄、同账本重跑、多窗口、晚到响应、备份内容及恢复后撤权。
- [界面测试](../../folioUITests/ModelUITests.swift)使用隔离账本与 [Debug 测试传输](../../folio/Infrastructure/Agent/ModelUITestTransport.swift)。选择正式服务预设也不会连接服务。离线测试能验证本地行为，不能证明任何线上账号、模型可用性或实际费用。
- 日后实测时先在设备里输入自己的配置，核对完整 URL，再选一项固定连接测试或虚构试用。无需分享个人账单或把密钥写入源码、启动参数、截图、日志或聊天。
