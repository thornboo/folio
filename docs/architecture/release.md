# folio 1.0 · 发布范围与上线检查

[工程设计](README.md) · [数据使用与申报](privacy.md) · [隐私政策内测稿](../../folio/Resources/PrivacyPolicy.txt) · [真机验收](device-checklist.md)

**当前结论　继续内部验收，暂缓提交 App Store。** RC1 使用 1.0（2），主应用和分享扩展同步递增构建号。内部代号不写入商店版本。主路径可以离线使用。发布主体、公开政策和支持网址、隐私申报、分发签名及[真实数据与真机验收](acceptance.md)仍待完成。以下范围是首版建议，实际包里保留的可选功能也要接受审核。

## 首版承诺

**建议商店文案**　把分散在银行卡、花呗和支付 App 的账单整理到一本账。导入对账，核对可能重复的付款，再看扣除还款、待付和储蓄预留后，本期还能花多少。

| 用户能做什么 | 实际实现和入口 | 首版边界 |
| --- | --- | --- |
| 开账、补旧账 | [开账向导](../../folio/Features/Home/OpeningGuide.swift)登记余额和欠款。[旧账迁移](imports.md#迁移历史账单)支持 iCost、鲨鱼记账的指定导出格式，先预览再确认，可按批撤销 | 已计入开账余额的历史流水只补统计。新版本导出模板待抽查，不能保证原应用所有字段无损迁移 |
| 记账和查账 | 一个本机账本，按账户、分类和项目整理，可检索迁移时保留的原标签。支持收支、转账、退款、[拆分与报销](swift.md#拆分与回款)、余额核对及撤销 | 分摊记录应收款，暂无多人共享账本或独立的标签管理页。手工增加银行卡无需卡号或网银登录 |
| 管理现金与欠款 | [分期与借贷](swift.md#分期与借贷)、信用账单和还款、冻结及待结算、订阅、[预算](swift.md#预算与订阅)、[储蓄](savings.md)、[心愿单](wishlist.md)和 30／60／90 天预测 | 预计收入到账前不增加当前可用现金。预算只跟踪消费。原卡预留和实际转账关联时避免重复占用。folio 不代扣、转账或放贷 |
| 导入和对账 | [导入](imports.md#批量对账与补漏)解析支付宝、微信支付、云闪付和银行导出文件，支持部分加密压缩包、本机图片识别与邮件文件 | 输入来自用户选择的文件或分享。冲突、缺少账户和疑似重复项留给用户确认。真实银行模板、密码包和截图质量待抽查 |
| 查资金、找异常 | [问 folio](agent-questions.md)、[财务分析](agent-finance.md)、[资金试算](agent-planning.md)和[分类学习](agent-habits.md)使用本机账本 | 支持已实现的中文问题和追问。工具按规则选择，金额来自账本计算。学习需启用，近 90 天同一来源至少三笔一致的明确选择才建议规则，启用需确认 |
| 保护和带走数据 | [应用锁与草稿](swift.md#应用锁与中断恢复)、隐藏金额、[手动加密备份](backup.md)、预览后整本恢复 | 应用锁默认关闭。凭据和自动授权不随备份迁移。没有自动云同步或跨设备合并 |

**明确延期**　股票和基金组合、行情和投资收益、跨平台多人协作、心愿价格追踪。首版不宣传系统级监听、跨 App 直接拉取每笔交易、每次付款实时入账、任意对话指令操作账本或投资建议。

## 哪些功能仍需外部验证

| 路径 | 正式版实际执行的内容 | 未验收时的替代路径 |
| --- | --- | --- |
| [本机 Agent](../../folio/Domain/Agent/AgentModel.swift) | 早期模拟模型的固定工具选择逻辑现在明确命名为 `LocalAgentRouter`。真实金额、匹配、预览、写入和撤销由本机执行。外部服务没有直接写账工具 | 离线可手动核对和记账。未实现通用大模型自主规划与执行 |
| [外部 AI](agent-providers.md) | [真实 HTTPS 请求](../../folio/Infrastructure/Agent/ModelTransport.swift)支持 Chat Completions、Responses、Messages 和 Gemini generateContent。配置后仍要预览和确认。图片需另授权，测试和虚构试用也可能计费 | 未验证具体供应商、计费、返回格式或识图能力。模型名与预设不能证明可用，保留本机识别、问答和核对 |
| [邮箱](imports.md#邮箱自动同步) | QQ、163 和自定义 IMAP 经 TLS 只读访问。保存时联网验证。后台有机会检查候选，前台处理明细，另行授权后可自动入账 | 真实服务器、授权码、后台唤醒与模板待测。用支付 App 文件为主，本地 .eml 补漏。保持邮箱同步关闭也能使用 |
| [分享与自动入账](share-inbox.md) | 分享扩展先存到 App Group。主应用在可处理时读取，按来源、商户、账户、额度、时效和用户授权处理。自动分类许可与自动入账许可独立 | 扩展分发签名、相册和文件分享真机链路待测。可在主应用选文件，先预览再手动确认 |
| [支付通知](payment-capture.md)、[Siri 与快捷指令](shortcuts.md) | 只处理系统动作传来的输入。通知接收与自动入账需分别授权。自动记账还需支付平台、银行证据和规则匹配，可用正式账单核销 | [Apple 快捷指令指南](https://support.apple.com/guide/shortcuts/apdfbdbd7123/10.0/ios/27)列出通知触发。具体来源能否传入完整变量、锁屏和后台送达均待 iOS 27 真机测试。漏记用正式文件核对 |

以上集成在 Release 中有入口。对尚未通过验收的功能，提交前应选择完成验收或从候选包移除对应入口并重新核包。仅删宣传文案无法替代功能验收。

## 功能可用性与错误处理

| 入口 | 本机能判断什么 | 接下来怎么做 |
| --- | --- | --- |
| 图片记账、AI 与隐私 | 配置能否读取、当前账本授权、图片支持和许可、整批剩余次数。检查本身不发送请求 | 未授权或额度不足时用本机识别，或减少图片数量。配置满足条件仍需确认发送，服务连通性另验 |
| 支付通知、快捷指令 | 系统版本、来源设置是否可读，以及是否同时允许银行和支付平台 | 按提示在「快捷指令」配置对应自动化。folio 无法确认外部触发器已安装。缺少一方时用正式文件对账 |
| 邮箱同步 | 应用锁、系统后台刷新状态与本机设置 | 受限时解锁并用「立即同步」。后台执行时间由系统安排，详见 [Apple 后台刷新状态](https://developer.apple.com/documentation/uikit/uiapplication/backgroundrefreshstatus) |
| 账单、旧账本 | [只读试导入](imports.md#只读试导入)可按本地账户核对内容、重复和异常 | 预览不写账。需要入账时重新选取文件，核对实际账户与日期 |

[可用性判断](../../folio/App/FeatureAvailability.swift)不会授权扣款、自动记账或向外发送数据。[错误处理](../../folio/App/FolioIssue.swift)优先使用经审核的本机说明。可识别的引号、文件格式和授权问题提示具体处理方法。未知文件、系统和服务错误按操作给出提示，避免显示带私人路径或服务返回内容的错误原文。疑似写入中断时先核对结果，再决定是否重试。

## Debug 与 Release

| 检查事项 | 普通 Debug | Release |
| --- | --- | --- |
| 账本、偏好、邮箱与模型 | 正常安装使用持久账本、系统偏好、真实 IMAP 和模型传输 | 同一套路径。同一设备同一应用标识覆盖安装可能沿用原数据，切换配置不能隔离账本 |
| [演示账本](../../folio/Infrastructure/Agent/AgentDemo.swift)、[模拟邮箱](../../folio/Infrastructure/Import/ExampleIMAPStream.swift) | 另有临时练习账本、只读示例邮件和模拟邮箱。携带五份虚构文件 | [工程配置](../../project.yml)排除两份演示源码及五份文件，入口只编入 Debug |
| 隔离自动化 | [启动识别](../../folio/App/LedgerSession.swift)仅在测试宿主或有效测试 UUID 下切换临时账本和模拟服务。测试标识、虚构通知和文件注入受 Debug 限制 | 不编入上述注入路径。普通「用虚构账单试用」请求用户选定的服务，仍需确认 |
| 验证结论 | RC1 使用 iPhone 16e 模拟器，iOS 26.3.1。9 项单元测试、3 项界面测试通过，0 失败、0 跳过 | 通用 iOS 设备目标构建成功。未签名、未安装、未验证商店分发 |

2026 年 12 月 23 日用虚构文件核对了[试读与正式导入](../../folioUITests/ReconciliationUITests.swift)。工资卡以当天零点 5,000 元开账，同一笔 16.80 元的支付宝和银行记录，试读预计新增 1 笔、关联 1 笔。退出后现金和可支配金额都是 5,000 元。另在隔离账本正式确认后，两项均为 4,983.20 元。选择「保存时」开账时，更早的付款可能已经包含在期初余额中，应先核对开账边界。

## 首次使用

1. 还没开账时可离线阅读「隐私政策与数据使用」，从备份恢复，或直接建账户。使用支付宝绑卡付款时先添加实际扣款的银行卡，钱包只登记真实零钱。首次不要求注册、邮箱、模型密钥或生物识别。
2. [模拟器用例](../../folioUITests/FolioUITests.swift)验证空账本不能直接跳过现金账户。建立 5,000 元测试卡，跳过可选欠款和收支计划，进入迁移选择页再返回，完成后首页仍为 5,000 元。此用例没有选取真实文件。另用[虚构迁移测试](../../folioTests/Import/LegacyMigrationTests.swift)验证历史收支和重复付款。
3. 各编辑器保存即生效。中途关闭后从「资产 → 设置 → 开账向导」重新核对，向导从第一步开始，已保存账户仍在。也可直接进「迁移 iCost 或鲨鱼记账」。设置和「AI 与隐私」都有政策入口。
4. 建议在专用验收账本再手记一笔 16.80 元，核对现金 4,983.20 元，再撤销和重开。逐项记录在[真机清单](device-checklist.md)，缺少设备或授权时保留未测状态。

## 重复检查构建产物

RC1 的 Debug 和 Release 均为 1.0（2），最低系统 iOS 18，含 20 份迁移脚本和 3 份隐私清单。两个包的主应用均导出 6 个快捷指令动作。分享扩展没有引入 App Intents，Xcode 提示跳过该扩展的元数据提取。脚本按本次 SDK 的导出格式核对动作，切换工具链时需重新确认。Release 未发现已知测试标记或样例。

在仓库根目录运行以下命令。先用 XcodeGen 生成工程。无签名构建用于静态核对，目标是通用 iOS 设备，不会在 iPhone 上运行测试。

```sh
xcodegen generate
build_dir="$(mktemp -d)"
xcodebuild -project folio.xcodeproj -scheme folio -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath "$build_dir" \
  -jobs 3 CODE_SIGNING_ALLOWED=NO build
app="$build_dir/Build/Products/Release-iphoneos/folio.app"
python3 scripts/check_release.py "$app" --report "$build_dir/folio-check.json"
python3 scripts/check_release.py "$app" --submission
```

[检查脚本](../../scripts/check_release.py)只读现有包，不联网。可加 `--debug /path/to/Debug-iphonesimulator/folio.app` 对照本地 Debug 包。核对版本、最低系统、应用组、主程序与分享扩展可执行文件、App Intents 元数据、邮件刷新声明、SQL 迁移、离线政策、主应用和扩展及 GRDB 隐私清单。Release 额外筛查测试标记、样本和常见密钥格式。静态检查无法覆盖全部误打包情形，也无法证明设备上的签名权限可用。

`--report` 只在包外新建文件，已有文件会保留。报告含构建信息、Release 内容指纹、Debug 对照状态、待解决项和未验证范围。指纹按相对路径排序，依次写入 UTF-8 路径、零字节及文件内容的 SHA-256 摘要，再计算整体 SHA-256。用于复核同一份包，重新构建或签名后需重新检查。

`--submission` 遇到内测稿、缺少 HTTPS 政策地址或明显的本地及占位网址时返回非零。当前政策为内测稿，尚未提供公开地址。通过此项仍须人工确认链接可访问、内容与主体一致，以及下列审核事项。

## 提交前清单

- [ ] **主体和隐私**　明确发布主体、隐私联系渠道与支持网址，核准政策，发布公开网页，按[数据使用说明](privacy.md)配置 App 内链接与 App Store Connect。逐项核查服务商条款、数据类别和留存。
- [ ] **发布地区**　确定首发地区。若选中国大陆，核对适用的备案信息、主体和功能所需材料，检查模型服务可用性与数据处理条件。[Apple 中国大陆合规说明](https://developer.apple.com/help/app-store-connect/manage-compliance-information/view-china-mainland-compliance-information)
- [ ] **分发归档**　复核[两个目标及 App Group](../../Config/README.md)、分发证书、描述文件和归档内实际签名权限。用 Xcode Organizer 检查归档和隐私报告，确认依赖与[第三方 SDK 要求](https://developer.apple.com/support/third-party-SDK-requirements/)相符。备份加密、ZIP 解密、TLS 和依赖均需纳入[出口合规判断](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)。
- [ ] **构建时限**　本轮为 Xcode 26.3、iOS 26.2 SDK、最低 iOS 18。按 [Apple 当前最低要求](https://developer.apple.com/news/upcoming-requirements/)与[提交时间表](https://developer.apple.com/app-store/submitting/)，2027 年 4 月起 上传 iOS 应用须使用 iOS 27 SDK 或更高版本，部署目标须为 iOS 15 或更高版本。提交前按实际日期复核，SDK 版本与用户安装门槛分开判断。
- [ ] **设备与材料**　完成[真机验收](device-checklist.md)，覆盖最低支持系统、近期系统、不同屏幕及 iPad。核准版本号和构建号、年龄分级、分类、价格、支持与隐私网址、说明和脱敏截图。仅使用已验收能力制作商店素材。
- [ ] **审核备注**　说明无需注册，给出空账本开账、手记、撤销、可选导入与离线操作路径。需审核的外部集成应另备可用且可撤销的专用测试条件，不能交付个人账本、私人授权码或仓库密钥。
