# folio · 数据使用与隐私申报核对

[首版范围](release.md) · [用户可读的隐私政策内测稿](../../folio/Resources/PrivacyPolicy.txt) · [真机验收](device-checklist.md)

这份表用于核对实现、隐私政策和 App Store Connect 填报。它记录代码中的数据路径，未替发布主体确认法律适用、第三方条款或商店标签。

## 一份政策，三个入口

- 建账前在首页「开账向导」下方打开「隐私政策与数据使用」。
- 建账后从「资产 → 设置 → 数据与安全」进入，或在「AI 与隐私」查看。
- [阅读页](../../folio/Features/Settings/PrivacyPolicyView.swift)直接读取主包内的 [PrivacyPolicy.txt](../../folio/Resources/PrivacyPolicy.txt)。每节首行为标题、下方为正文，各节之间空一行。离线可读。只有配置 HTTPS 地址时才出现网页版链接，点开后由系统访问网站。

首次阅读不等于授权联网、朗读或记账。按功能请求许可，在传输前说明接收方和用途。AI 允许用于本账本、允许特定字段、确认单次发送和自动入账是不同的操作。[Apple 审核指南 5.1](https://developer.apple.com/app-store/review/guidelines/#privacy)

## 哪些信息在哪里处理

| 功能 | 内容、目的和接收方 | 保存、撤回和删除 |
| --- | --- | --- |
| [个人账本](database.md) | 账户、余额、收支、商户、备注、债务、预算、心愿等留在本机。用于统计、查账、规划和对账。没有 folio 账号或自营账本上传接口 | 记录及撤销历史保留在本机数据库。手动撤销会保留审计记录。当前没有应用内一键清除所有数据的功能 |
| [本机整理](agent.md)与[手记草稿](../../folio/Infrastructure/Persistence/ManualEntryDraft.swift) | 问答输入在当前会话中处理。工具选择与规则学习离线执行。草稿可包含金额、备注和账户 | 对话不作为完整聊天历史持久化。任务、证据引用、偏好及一份草稿可另存在本机。取消手记可放弃草稿，恢复账本后旧授权失效 |
| [文件与图像](imports.md#文件和隐私) | 用户选择的表格、截图、邮件文件及压缩包在本机解析。交易字段和查重摘要可能包含敏感信息 | 标准化记录和来源摘要可随账本备份。原图及原文件不随账本打包。撤销导入不会删除原始文件 |
| [分享与快捷指令收件箱](../../Shared/ShareFolder.swift) | 扩展和主应用通过 App Group 交接选中的原件。自动整理使用本机解析和文字识别 | 共享副本采用文件保护并标记排除系统备份。写入未完成的旧临时文件在扫描时清理。已接收的文件可能保留至处理或移除，不能承诺一天后全部删除 |
| [支付通知](../../folio/Infrastructure/Import/PaymentNoticeJournal.swift)和 [Siri](../../folio/App/Shortcuts/ShortcutSession.swift) | 快捷指令传入通知，folio 在本机提取字段及摘要。Siri 和语音输入由系统处理。朗读金额需单独授权且金额可见 | 待处理队列不保存通知原文，最多 64 条，超过 30 天在下次读取时清理。停用来源清对应待办，已入账流水保留。系统自动化另行删除 |
| [外部模型](../../folio/Infrastructure/Agent/ModelTransport.swift) | 连接测试、虚构试用或经确认的分析请求发送到用户选择的 HTTPS 服务。服务或中转网关会收到认证信息、模型名、请求内容，并可能记录 IP 和用量 | 地址、模型、密钥及授权由[设备配置](../../folio/Infrastructure/Agent/ModelVault.swift)管理。停用分析保留配置。删除本机服务与密钥后，到签发方撤销密钥并按需申请删除服务端记录 |
| [文本分析](../../folio/Domain/Agent/ModelPrompt.swift) | 只发送预览中本次选用的类型、笔数、范围、分组、档位、临时编号、提醒类型或限定的问句关键词。余额核对仅发线索类型、笔数与编号 | 不传整本账、原始问句、商户名、备注或精确交易金额。即使是摘要，也可能推断财务状况。已发送内容的保留期限取决于服务条款 |
| [外部图片识别](agent-receipts.md) | 单独授权并核对预览后，每张发送处理过的 JPEG 和提示词。遮挡可能遗漏金额、姓名、商户、卡号和其他个人信息，不适用文本摘要的字段限制 | 每张单独计次。取消可以停止后续发送，无法收回已发送的内容。保留本机识别选项。自动入账还要单独核对账户和限额 |
| [邮箱](../../folio/Infrastructure/Import/MailboxService.swift) | 保存时登录选定的 IMAP 服务器，凭据使用本机钥匙串。只读筛选收件箱，按需或按同步授权读取正文和附件。授权码本身可能允许访问整个邮箱 | [增量进度](../../folio/Domain/Import/MailSyncJournal.swift)保留邮件标识、日期、指纹、状态和统计。停用同步保留进度与待办。移除邮箱清除相应本机配置和待办，原邮件和账目保留，授权码需向邮箱服务商撤销 |
| [应用锁](../../folio/App/AppLock.swift)和[备份](backup.md) | 系统返回身份验证结果。设备文件保护、应用锁和独立密码加密的导出文件各自生效。用户选择的云盘可接收备份文件 | 账本备份包含已撤销记录，不含邮箱和模型凭据、导出密码或设备权限。恢复前副本可手动删除，损坏的旧库可能保留。系统备份和外部导出文件需分别管理 |

## App Store Connect 填报前

1. **区分本机处理和收集。** 仅在设备处理的数据不按离设备收集申报。数据传出后，要根据开发者或第三方合作伙伴能否在实时服务所需时间之外访问它，逐项判断。用户可选或自行提供密钥，均不足以直接认定豁免。[Apple App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)
2. **记录每个外部接收方。** 对计划支持的模型服务、代理、邮箱和网页逐一确认实际用途、保存地区及期限、日志、训练用途、转交对象和删除渠道。自定义地址由用户决定，不能为任意服务器保证零留存。若无法确认首版的处理边界，收窄相关功能并重做包检查和政策核对。
3. **逐项决定隐私标签。** 按实际使用复核财务信息、购买记录、用户内容中的图片或邮件、电子邮箱地址、使用数据和标识符等候选类型。分别确认是否收集、用于什么目的、是否关联身份、是否跟踪及能否适用例外。上述是核对范围。当前没有替所有供应商勾选「未收集数据」。
4. **形成可发布版本。** 补齐真实运营主体、支持和隐私联系渠道、有效日期、适用地区及处理请求途径。完成审核后将同一份正文发布到无需登录即可访问的 HTTPS 页面。将实际地址作为构建设置 `FOLIO_PRIVACY_POLICY_URL` 传入 [Info.plist](../../Config/Folio-Info.plist) 并在 [App Store Connect](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/) 填写。归档后点开验证，不使用占位网址或个人凭据。
5. **复查撤回。** 用隔离测试数据检查移除邮箱、停用分析、删除服务密钥、关闭通知来源和自动入账规则。核对旧授权、旧预览与已写入交易的处置。退出测试前清理专用服务端凭据，避免在反馈中传送个人账单。

## 隐私清单和归档

| 目标 | 调用和声明 |
| --- | --- |
| [folio](../../folio/Resources/PrivacyInfo.xcprivacy) | 应用自身的偏好和锁设置使用 UserDefaults，填写 `CA92.1`。本机恢复副本和共享收件箱使用容器内文件创建时间，填写 `C617.1` |
| [FolioShare](../../ShareExtension/PrivacyInfo.xcprivacy) | 共享目录文件时间戳填写 `C617.1`。当前共享的是文件，未使用组偏好 |
| GRDB 7.12.1 | 依赖随包提供 `GRDB_GRDB.bundle/PrivacyInfo.xcprivacy`。升级后需复查依赖自己的声明 |

两个自有目标均声明不跟踪。隐私清单说明受管接口的使用理由，不能替代数据处理核对和商店标签。新增 SDK、共用偏好、在容器外读取时间戳或改变处理用途时，重新核对 [Apple 的 API 类别和原因](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)和[声明要求](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)。
