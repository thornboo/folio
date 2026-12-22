# folio · 账本与工程设计

**[Core.12 · 首版候选验收](acceptance.md)** 从「账单 → 导入 → 只读试导入」检查支付、银行和旧账本文件。查看[功能可用性与错误处理](release.md#功能可用性与错误处理)、核包方法和首轮验收记录。

**[Core.11 · 首版发布范围与上线检查](release.md)** 区分离线功能、外部服务和调试演示。查看[隐私政策内测稿](../../folio/Resources/PrivacyPolicy.txt)、[数据使用说明](privacy.md)及[真机验收清单](device-checklist.md)。

**[Core.10 · 应用锁与中断恢复](swift.md#应用锁与中断恢复)** 在「资产 → 设置 → 应用锁」按需启用身份验证。查看草稿恢复、并发保存与跨版本升级的保护范围，按[真机验收清单](device-checklist.md)检查设备相关行为。

**[Core.9 · 大账本与月末验证](swift.md#大账本与月末验证)** 用虚构账单复现万笔迁移、通知中断重试和加密备份恢复，再从开账走到次月还款。可核对漏记的 8 元车费、月底余额和发薪前可支配金额。

**[Core.8 · 迁移历史账单](imports.md#迁移历史账单)** 在[开账向导](swift.md#开账与迁移)里填写余额与欠款，再核对 iCost 和鲨鱼记账的旧流水。开账前的消费进入原日期的统计，已记过的付款可直接关联。[两份虚构样例](imports.md#用两份样例核对迁移结果)演示跨平台重叠和分批撤销。

**[Core.7 · 拆分与回款](swift.md#拆分与回款)** 一人付了 600 元，自己承担 150 元，剩下 450 元分人跟踪。代付和报销到账只收回应收款。[整理历史账单](swift.md#整理历史账单)支持合并查看、整批修正和撤销、确认商户别名、定位账本异常。

**[Core.6 · 预算与订阅](swift.md#预算与订阅)** 可按周期、分类和项目查看实际支出，在「规划」核对[本期调整建议](agent-planning.md#消费预算建议与本期调整)。预算不占用现金。订阅使用同一条周期待付，账单核销后推进到下一次续费。

**[8H.1 · 统一待办与 8H.2 · 记账日报](share-inbox.md#待办与记账日报)** 首页可直接核对冲突、查看今天实际花了多少，以及哪些交易自动入账或由正式账单核销。日报和收件箱共用账本快照，隐藏金额时一并收起。

**[8G.2C · 通知入账与正式账单核销](payment-capture.md#通知入账与正式账单核销)** 在接收权限之外，单独授权平台、扣款账户、商户和额度。支付 App 与银行的两条通知相互印证后记一笔，正式账单导入时补充凭证。异常可核对，入账可撤销。[虚构样例](../../folioTests/Import/NoticePostingTests.swift)覆盖自动入账、核销和撤销后的补记。

**[8G.2B · 支付通知自动化](shortcuts.md#接收支付通知)** 在 folio 逐个允许支付 App 或银行，再由用户在 iOS 27 快捷指令中配置通知触发条件。后台只保存核对所需字段，回到前台核对账户、重复提醒和正式账单。目前用模拟输入验证，真机触发待测。

**[8G.2A · 模拟支付通知](payment-capture.md#模拟通知解析与核对)** 通过虚构的银行、支付宝、微信支付和云闪付通知，检查隐私过滤、扣款账户匹配和跨来源查重。

**[8G.3 · 可支配金额与核对进度](imports.md#可支配金额与核对进度)** 当账单还没核对完时，首页标明金额为估算。点进账单导入页，可查看各来源已核对到哪天、下一期核对范围和待确认流水。

**[8G.1 · 支付 App 账单导入](imports.md#批量对账与补漏)** 支持多份 ZIP 和表格混选，在设备上逐个解锁、核对后再入账。[8G.2 可行性研究](payment-capture.md)说明 iOS 上能获得的付款凭证和自动化限制。

**[第八阶段 8F.3 · 邮箱自动同步](imports.md#邮箱自动同步)** 支付 App 导出的文件和截图可直接分享给 folio。选用邮箱补充银行月结单、信用卡账单和主动申请的导出文件时，可按邮箱开启增量检查，按平台单独授权附件入账。

**[第八阶段 8F.2 · 从邮箱查找](imports.md#从邮箱查找)** 支持 QQ 邮箱、163 邮箱和自定义 IMAP。凭据只保存在本机钥匙串。按需筛选、点开单封邮件后读取正文和附件。Debug 可试用模拟邮箱。

**[第八阶段 8F.1 · 邮件账单](imports.md#邮件账单)** 在本机打开一封邮件，分开核对还款摘要和流水，再对明细查重。Debug 内置的虚构示例可直接预览，无需连接邮箱。

**[第八阶段 8E · Siri、快捷指令与操作按钮](shortcuts.md)** 说一笔支出、查看可支配金额，或把截图和账单文件交给收件箱。朗读金额和沿用自动入账规则需要分别开启。

**[第八阶段 8D · 批量对账与补漏](imports.md#批量对账与补漏)** 同时选择支付宝、微信支付、云闪付和银行卡账单，在本机比对同一批和账本已有的流水。可按周或按月跟进每个来源的核对进度。

**[第八阶段 8A 至 8C · 分享、收件箱与自动入账](share-inbox.md)** 在 iOS 的分享面板选择 folio，再回到应用处理单张或多张截图、CSV、TSV 和 XLSX。默认只做本机识别和对账。可按批授权，也可指定平台、扣款账户、商户和限额，长期自动记录熟悉的支出。

**[第七阶段 7B · 个性化资金方案](agent-planning.md)** 在「规划 → 资金计划」或「问 folio」按消费习惯试算。核对到期账单、已存和基本生活费后，可逐项确认储蓄或心愿预留。

**[第七阶段 7A.5 · 图片记账](agent-receipts.md)** 在「账单 → 导入」一次核对 1 至 8 张凭证。可以只在本机识别，也可以逐批预览后发送给支持识图的模型。自动入账另需选择账户和限额。

**[财务 Agent 第七阶段 7A](agent-questions.md)** 在「总览 → 问 folio」用中文查询实际账本，按日期、渠道、账户和分类追问，逐笔核对计算依据。默认本机运行，外部模型只能在逐次确认后帮助识别问题类型。

**[财务 Agent 第六阶段](agent-finance.md)** 在「总览 → 财务分析」比较两期小额消费、预测发薪前的现金和预算缺口，试算心愿对后续付款的影响。预警在本机计算，外部排序需要单独授权。

**[财务 Agent 第五阶段](agent-habits.md)** 可以从建议打开原账单、核对和撤销。可选的本机习惯学习会根据明确的分类选择推荐规则。用户确认后，[自动分类](agent-rules.md)才会对新导入的支出生效。Debug 可用[四份虚构账单](agent.md)和[练习账本](agent-actions.md)试用核对与撤销。联网和修改账本分别授权。

| 想了解什么 | 对应设计 | 可运行的依据 |
| --- | --- | --- |
| 从系统分享收到账单后如何处理 | [分享与收件箱](share-inbox.md) | [文件交接](../../folioTests/Import/ShareFolderTests.swift) · [授权与重放](../../folioTests/Import/InboxStatementTests.swift) |
| 何时自动入账，怎样停用或撤销 | [持续授权](share-inbox.md#持续授权) | [设备授权](../../folioTests/Import/PostingPolicyTests.swift) · [额度、查重与撤销](../../folioTests/Import/StandingImportTests.swift) · [规则界面](../../folioUITests/PostingUITests.swift) |
| 还能存多少、怎样按日安排花销和确认预留 | [个性化资金方案](agent-planning.md) | [预算试算](../../folioTests/Planning/FundingPlanTests.swift) · [确认和重试](../../folioTests/Planning/FundingOfferTests.swift) · [界面流程](../../folioUITests/FundingUITests.swift) |
| 如何选图、检查遮挡、自动分类和防止重复扣款 | [图片记账](agent-receipts.md) | [识别到入账](../../folioTests/Import/ReceiptFlowTests.swift) · [界面测试](../../folioUITests/ReceiptUITests.swift) |
| 用中文查账、追问上个月和核对明细 | [问 folio](agent-questions.md) | [本机问答](../../folioTests/Agent/QuestionParserTests.swift) · [隐私与过期](../../folioTests/Agent/QuestionSessionTests.swift) · [界面流程](../../folioUITests/QuestionUITests.swift) |
| 预测资金缺口、比较消费和试算心愿 | [财务分析与资金预警](agent-finance.md) | [本机分析](../../folioTests/Agent/FinancialAnalysisTests.swift) · [界面流程](../../folioUITests/FinanceUITests.swift) |
| 从 AI 建议找到原流水，按手选习惯推荐分类规则 | [主动整理与分类习惯](agent-habits.md) | [建议对应的记录](../../folioTests/Agent/AgentFocusTests.swift) · [学习与撤回](../../folioTests/Agent/RuleSuggestionTests.swift) |
| 如何限定商户、付款账户和月额度，撤销一次自动分类 | [自动分类](agent-rules.md) | [导入和撤销测试](../../folioTests/Agent/RuleSessionTests.swift) |
| 怎样试用外部模型、限制账单分享和撤销许可 | [模型与隐私](agent-providers.md) | [四协议验证](../../folioTests/Agent/ModelIntegrationTests.swift) · [授权与恢复](../../folioTests/Agent/ModelSessionTests.swift) |
| 如何先看改动、确认记账、重启后再撤销 | [练习账本](agent-actions.md) | [受控操作](../../folioTests/Agent/AgentDecisionTests.swift) · [失败恢复](../../folioTests/Agent/AgentReplayTests.swift) · [界面测试](../../folioUITests/AgentActionUITests.swift) |
| 本机规则如何解释重复记录、查找退款和恢复进度 | [用 Debug 试一次](agent.md#在手机上试一次) | [只读工具](../../folioTests/Agent/AgentReadToolsTests.swift) · [中断恢复](../../folioTests/Agent/AgentCoordinatorTests.swift) · [界面测试](../../folioUITests/AgentUITests.swift) |
| 原卡留钱和真实转账怎么只算一次 | [储蓄](savings.md) | [存取和部分关联](../../folioTests/Savings/SavingsTests.swift) · [跨月与防止重复占用](../../folioTests/Savings/SavingsPlanTests.swift) · [界面测试](../../folioUITests/SavingsUITests.swift) |
| 怎样备份、换机和撤回一次恢复 | [备份与恢复](backup.md) | [跨账本恢复](../../folioTests/Backup/BackupLedgerRoundTripTests.swift) · [异常文件与中断](../../folioTests/Backup/BackupSafetyTests.swift) |
| 同一笔钱能留给哪些心愿，购买和撤销后会怎样 | [心愿单](wishlist.md) | [预留与分配](../../folioTests/Wishlist/WishAllocationTests.swift) · [信用购买](../../folioTests/Wishlist/WishCreditTests.swift) · [界面测试](../../folioUITests/WishlistUITests.swift) |
| 如何一次核对多平台账单，补齐漏记 | [批量对账](imports.md#批量对账与补漏) | [跨平台查重与周期](../../folioTests/Import/BatchReconciliationTests.swift) · [界面](../../folioUITests/ReconciliationUITests.swift) |
| 如何导入四份账单，核对异常并撤销 | [导入试用](imports.md#用四份虚构账单试一次) | [文件读取与余额测试](../../folioTests/Import/ExampleStatementTests.swift) · [界面测试](../../folioUITests/ImportUITests.swift) |
| 每天几笔小额支出，一个月加起来有多少 | [小额消费](imports.md#看清小额消费) | [分组与退款计算](../../folio/Domain/Ledger/SmallSpending.swift) · [统计测试](../../folioTests/SmallSpendingTests.swift) |
| 发薪前还有多少钱可以用，已买的东西会不会扣两次 | [资金计划实测流程](swift.md#资金计划实测流程) | [可支配金额与试算](../../folio/Domain/Planning/CashPlan.swift) · [跨账户测试](../../folioTests/Persistence/PlanningFlowTests.swift) |
| 怎样核对花呗或信用卡账单，分次还款和纠错 | [信用账户实测流程](swift.md#信用账户实测流程) | [账期规则](../../folio/Domain/Ledger/CreditCycle.swift) · [账户与账单测试](../../folioTests/Persistence/CreditLedgerTests.swift) |
| 记了一笔咖啡钱，重启后能否查到、改分类和撤销 | [本地记账流程](swift.md#本地记账流程) | [界面测试](../../folioUITests/FolioUITests.swift) · [磁盘读写测试](../../folioTests/Persistence/LocalLedgerTests.swift) |
| 支付宝和银行卡各提醒了一次，为什么只记一笔 | [账本、来源与核对](database.md#从两个提醒到一笔消费) | [来源关联与退款测试](../../folioTests/Import/ReconciliationTests.swift) |
| 一台 ¥15,000 的电脑分 24 期，为什么今天还可以花的钱会变 | [分期和首页双金额](database.md#分期和首页双金额) | [计算规则](../../folio/Domain/Planning/SpendingPlan.swift) · [还款测试](../../folioTests/Persistence/DebtTests.swift) |
| 新增一个页面、支付来源或数据库版本，代码放哪里 | [Swift 工程结构](swift.md) | [工程配置](../../project.yml) · [SQLite 初始迁移](../../folio/Infrastructure/Persistence/Migrations/001_initial.sql) |

## 第一版设计范围

一个人共用一本账。项目、标签和二级分类提供不同视角。数据优先保存在设备上，首版按人民币分核算。消费、账户余额和资金预留各自有唯一的数据来源。

- **消费与余额**从已过账分录汇总。收款人、支付渠道、资金账户各自独立。
- **债务与现金流**从未结清的本金、利息和费用推导。账单总额用于对账。现金预测不把未到账工资当作已有现金。
- **储蓄、心愿与还款预留**只影响可安排金额。每次增加和释放都留记录。当前逐次确认，未来自动攒钱和自动释放需分别授权。
- **操作权限**由本地应用核对。本机工具只处理已允许的操作，外部模型不能自行写账。商户名、账单内容和模型输出都不具备执行权限。

[储蓄示例](savings.md#跟着一笔钱核对)用工资卡和储蓄卡核对两种存法。存放账户变化时，现金总额和已存金额保持不变。

## 当前工程能验证什么

打开 `folio.xcodeproj`，选择 `folio` 运行。首次启动可从右上角「从备份恢复」找回账本，或点「添加账户」设置开账日期和期初余额。添加首个账户后，底部有四个入口。

| 页面 | 可以做什么 |
| --- | --- |
| 总览 | 主数字是本期可支配金额，下方「扣完待付还剩」是预计现金余量。点「记一笔」录入支出、收入或转账，点「买前试算」比较现金、花呗和信用卡。试算不产生流水。「财务分析」可展开时间线，核对资金缺口、小额消费和购买影响。 |
| 账单 | 按月或类型查看流水，输入备注、分类、渠道或账户可跨月搜索。详情里可按条件编辑、改分类或撤销。在「…」中[拆分与跟踪回款](swift.md#拆分与回款)、[批量修正或检查账本](swift.md#整理历史账单)。点「收件箱」预览本地账单文件或选择付款与退款图片。点「账单整理」确认分类、关联重复来源、核实退款或查看操作记录。有符合条件的消费时，可查看「近 30 天小额消费」。 |
| 规划 | 在「资金计划 → 设置」填写发薪日、应急金和基本生活费。[收入和固定待付](swift.md#收入和现金流预测)支持按周、月、季或年重复，也可关联已有流水。按 30、60 或 90 天查看现金流和还款压力。「储蓄」支持原卡预留、关联实际转账、取出和每月建议。切到「心愿单」可收藏、预留和释放资金、查看分配建议、设置冷静期并登记购买。撤销消费会恢复原心愿预留。 |
| 资产 | 查看净资金、可用现金、应收和欠款。在花呗或信用卡详情核对出账、还款或转分期。进入「分期与借贷」登记消费贷款、个人借入借出、部分收还款和提前结清。 |

「资产 → 设置 → AI 与隐私」管理服务、许可和用量。打开「账单 → 账单整理 → AI 建议」可按次选择分享范围。自动整理始终在本机完成。

在「资产 → 设置」调整外观、隐藏金额或修改小额消费上限。点「备份与恢复」将整本账加密导出到系统「文件」。换机时先校验备份，确认后整本恢复。恢复前的账本会留一份本地加密副本。忘记密码无法解密，请分开保管。

隐藏金额时仍可记新账、创建心愿和查看隐藏金额的详情。长按流水只提供查看。编辑已有流水、买前试算、修改资金计划、登记还款、调整小额消费上限、存取储蓄、动用心愿预留或导入账单前，需要先主动显示金额。备注和商户名中的数字仍按原文展示。

[分期与借贷](swift.md#分期与借贷)按合同的总本金、总利息和总费用排期。每次收款、还款和减免都需确认。folio 只更新本地账本，不向银行发起放款、扣款或转账。

当前账本版本为 20。已有账本升级时，待执行的迁移和版本记录在同一个事务中提交。界面测试使用虚构数据和隔离的临时库。

[导入与样例](imports.md) · [数据库设计与关系图](database.md) · [工程结构与验证命令](swift.md)
