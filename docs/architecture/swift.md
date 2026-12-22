# folio · Swift 工程结构

[设计入口](README.md) · [导入实测](imports.md) · [备份与恢复](backup.md) · [心愿单](wishlist.md) · [储蓄](savings.md) · [数据库设计](database.md) · [XcodeGen 配置](../../project.yml)

工程包含 SwiftUI 主应用、[分享扩展](share-inbox.md)、单元测试和 UI 测试目标。Swift 6 语言模式，最低 iOS 18。先按职责分目录，日常开发只需打开 `folio.xcodeproj` 的 `folio` scheme。根目录的 `project.yml` 是工程配置来源。

[Agent 的 Swift 模块和验收](agent-swift.md)区分已落地的离线整理、[逐次确认和撤销](agent-actions.md)、[外部模型](agent-providers.md)、[本机自动分类](agent-rules.md)、[主动整理和分类习惯](agent-habits.md)以及后续接口。XcodeGen 将四份虚构账单放入 App 资源，供独立示例账本使用。

## 已落地的目录

```text
folio/
├── project.yml
├── Config/
│   ├── README.md
│   ├── Folio-Info.plist
│   ├── Folio.entitlements
│   └── Signing.xcconfig
├── ShareExtension/
│   ├── Info.plist
│   └── ShareViewController.swift
├── Shared/
│   ├── ShareFolder.swift
│   └── ShareWriter.swift
├── folio.xcodeproj/
├── docs/architecture/
│   ├── README.md
│   ├── agent.md
│   ├── agent-actions.md
│   ├── agent-habits.md
│   ├── agent-providers.md
│   ├── agent-rules.md
│   ├── agent-storage.md
│   ├── agent-swift.md
│   ├── agent-tools.md
│   ├── backup.md
│   ├── database.md
│   ├── imports.md
│   ├── savings.md
│   ├── swift.md
│   └── wishlist.md
├── folio/
│   ├── App/
│   │   ├── Agent/
│   │   │   ├── AgentCoordinator.swift
│   │   │   ├── AgentDecisionSession.swift
│   │   │   ├── AgentFocus.swift
│   │   │   ├── AgentProposals.swift
│   │   │   ├── AgentSession.swift
│   │   │   ├── FinancialAnalysis.swift
│   │   │   ├── HabitSession.swift
│   │   │   ├── ModelSession.swift
│   │   │   ├── QuestionSession.swift
│   │   │   └── RuleSession.swift
│   │   ├── AppLock.swift
│   │   ├── ScenePrivacy.swift
│   │   ├── LedgerSession.swift
│   │   └── FolioApp.swift
│   ├── Domain/
│   │   ├── Agent/
│   │   │   ├── AgentActionBook.swift
│   │   │   ├── AgentDecision.swift
│   │   │   ├── AgentDigest.swift
│   │   │   ├── AgentModel.swift
│   │   │   ├── AgentReadTools.swift
│   │   │   ├── ClassificationRule.swift
│   │   │   ├── LedgerQuestion.swift
│   │   │   ├── BudgetQuestion.swift
│   │   │   ├── ModelEndpoint.swift
│   │   │   ├── ModelPreferences.swift
│   │   │   ├── ModelPrompt.swift
│   │   │   ├── OutlookQuestion.swift
│   │   │   ├── QuestionLedger.swift
│   │   │   ├── QuestionParser.swift
│   │   │   ├── QuestionPeriod.swift
│   │   │   ├── QuestionPlan.swift
│   │   │   ├── QuestionSketch.swift
│   │   │   ├── QuestionTerms.swift
│   │   │   ├── RulePhrase.swift
│   │   │   ├── RuleSuggestion.swift
│   │   │   └── SmallSpendingAnalysis.swift
│   │   ├── Import/
│   │   │   ├── EvidenceReview.swift
│   │   │   ├── ImportModels.swift
│   │   │   ├── ImportPlanner.swift
│   │   │   ├── LegacyCategory.swift
│   │   │   ├── LegacyExport.swift
│   │   │   ├── LegacyMatches.swift
│   │   │   ├── LegacyMigration.swift
│   │   │   ├── LegacyPlanner.swift
│   │   │   └── StatementDocument.swift
│   │   ├── Ledger/
│   │   │   ├── AccountKind.swift
│   │   │   ├── CreditCycle.swift
│   │   │   ├── CreditModels.swift
│   │   │   ├── BatchCorrection.swift
│   │   │   ├── ExpenseAllocation.swift
│   │   │   ├── LedgerHealth.swift
│   │   │   ├── MerchantBook.swift
│   │   │   ├── LedgerModels.swift
│   │   │   ├── LedgerProject.swift
│   │   │   ├── SmallSpending.swift
│   │   │   └── Yuan.swift
│   │   ├── Planning/
│   │   │   ├── CashForecast.swift
│   │   │   ├── CashOutlook.swift
│   │   │   ├── CashPlan.swift
│   │   │   ├── IncomePlan.swift
│   │   │   ├── OutlookGuidance.swift
│   │   │   ├── PlanningModels.swift
│   │   │   ├── PlanningWindow.swift
│   │   │   ├── SpendingPlan.swift
│   │   │   ├── SpendingBudget.swift
│   │   │   ├── BudgetPeriod.swift
│   │   │   ├── BudgetHistory.swift
│   │   │   ├── BudgetReview.swift
│   │   │   └── Subscription.swift
│   │   ├── Savings/
│   │   │   ├── Savings.swift
│   │   │   └── SavingsBook.swift
│   │   └── Wishlist/
│   │       ├── Wish.swift
│   │       ├── WishAllocation.swift
│   │       └── WishImpact.swift
│   ├── Infrastructure/
│   │   ├── Agent/
│   │   │   ├── AgentDemo.swift
│   │   │   ├── AgentReviewKey.swift
│   │   │   ├── AgentTaskStore.swift
│   │   │   ├── AgentWorkspace.swift
│   │   │   ├── HabitPreferences.swift
│   │   │   ├── ModelCodec.swift
│   │   │   ├── ModelKeychain.swift
│   │   │   ├── ModelTransport.swift
│   │   │   ├── ModelUITestTransport.swift
│   │   │   └── ModelVault.swift
│   │   ├── Backup/
│   │   │   ├── BackupCipher.swift
│   │   │   ├── BackupFiles.swift
│   │   │   ├── BackupValidation.swift
│   │   │   ├── LedgerBackup.swift
│   │   │   └── LedgerLocation.swift
│   │   ├── Import/
│   │   │   ├── DelimitedReader.swift
│   │   │   ├── LegacyReader.swift
│   │   │   ├── StatementReader.swift
│   │   │   ├── StatementValues.swift
│   │   │   ├── XLSXArchive.swift
│   │   │   └── XLSXReader.swift
│   │   └── Persistence/
│   │       ├── AccountSettings.swift
│   │       ├── AgentClassification.swift
│   │       ├── AgentReceipts.swift
│   │       ├── AgentWrites.swift
│   │       ├── BatchCorrectionCommands.swift
│   │       ├── BillCommands.swift
│   │       ├── BillSchedule.swift
│   │       ├── BudgetCommands.swift
│   │       ├── BudgetQueries.swift
│   │       ├── CategoryChoices.swift
│   │       ├── CreditAccounts.swift
│   │       ├── CreditQueries.swift
│   │       ├── CreditRepayments.swift
│   │       ├── CreditStatements.swift
│   │       ├── ExpenseCommands.swift
│   │       ├── ExpenseQueries.swift
│   │       ├── ExpenseRecoveries.swift
│   │       ├── MerchantCommands.swift
│   │       ├── ImportCommands.swift
│   │       ├── ImportQueries.swift
│   │       ├── ImportResolution.swift
│   │       ├── ImportUndo.swift
│   │       ├── IncomeCommands.swift
│   │       ├── IncomeSchedule.swift
│   │       ├── ManualEntryDraft.swift
│   │       ├── LedgerStore.swift
│   │       ├── LedgerCommands.swift
│   │       ├── LedgerQueries.swift
│   │       ├── LegacyClassification.swift
│   │       ├── LegacyCommands.swift
│   │       ├── LegacyQueries.swift
│   │       ├── PlanningQueries.swift
│   │       ├── PlanningSettingsStore.swift
│   │       ├── ProjectCommands.swift
│   │       ├── SubscriptionStore.swift
│   │       ├── RuleImport.swift
│   │       ├── RuleRegistry.swift
│   │       ├── SavingsCommands.swift
│   │       ├── SavingsQueries.swift
│   │       ├── WishAllocationStore.swift
│   │       ├── WishCommands.swift
│   │       ├── WishPurchases.swift
│   │       ├── WishQueries.swift
│   │       └── Migrations/
│   │           ├── 001_initial.sql
│   │           ├── 002_planning.sql
│   │           ├── 003_imports.sql
│   │           ├── 004_order_revisions.sql
│   │           ├── 005_wishlist.sql
│   │           ├── 006_savings.sql
│   │           ├── 007_agent_receipts.sql
│   │           ├── 008_agent_rules.sql
│   │           ├── 009_opening_time.sql
│   │           ├── 010_credit_refunds.sql
│   │           ├── 011_balance_checks.sql
│   │           ├── 012_fund_items.sql
│   │           ├── 013_financing.sql
│   │           ├── 014_income_plans.sql
│   │           ├── 015_budgets.sql
│   │           ├── 016_subscriptions.sql
│   │           ├── 017_expense_shares.sql
│   │           ├── 018_batch_corrections.sql
│   │           ├── 019_expense_refunds.sql
│   │           └── 020_legacy_migration.sql
│   ├── Features/
│   │   ├── Agent/
│   │   │   ├── AgentActionSheet.swift
│   │   │   ├── AgentConfirmation.swift
│   │   │   ├── AgentDecisionHistory.swift
│   │   │   ├── AgentFindingRow.swift
│   │   │   ├── AgentFocusView.swift
│   │   │   ├── AgentReviewView.swift
│   │   │   ├── AgentSuggestions.swift
│   │   │   ├── AgentSpendingCard.swift
│   │   │   ├── ClassificationRulesView.swift
│   │   │   ├── FinancialAnalysisView.swift
│   │   │   ├── FinancialLabels.swift
│   │   │   ├── HabitViews.swift
│   │   │   ├── LedgerQuestionView.swift
│   │   │   ├── ModelLabels.swift
│   │   │   ├── ModelRequestView.swift
│   │   │   ├── ModelResultView.swift
│   │   │   ├── QuestionBubble.swift
│   │   │   ├── QuestionEvidenceView.swift
│   │   │   ├── QuestionPreviewView.swift
│   │   │   ├── RuleConfirmation.swift
│   │   │   ├── RuleEditor.swift
│   │   │   └── SpendingComparisonView.swift
│   │   ├── Backup/
│   │   │   ├── BackupCenter.swift
│   │   │   ├── BackupExportView.swift
│   │   │   └── BackupRestoreView.swift
│   │   ├── Design/
│   │   │   └── FolioDesign.swift
│   │   ├── Home/
│   │   │   ├── BalanceCard.swift
│   │   │   ├── ContentView.swift
│   │   │   ├── HomeTabView.swift
│   │   │   ├── OpeningGuide.swift
│   │   │   ├── LedgerBanner.swift
│   │   │   └── SmallSpendingView.swift
│   │   ├── Import/
│   │   │   ├── ImportCenter.swift
│   │   │   ├── ImportLabels.swift
│   │   │   ├── ImportPreviewView.swift
│   │   │   ├── LegacyMappingView.swift
│   │   │   ├── LegacyMigrationView.swift
│   │   │   ├── LegacyPreviewView.swift
│   │   │   └── ImportReviewView.swift
│   │   ├── Ledger/
│   │   │   ├── AccountEditor.swift
│   │   │   ├── ActivityTabView.swift
│   │   │   ├── BatchCorrectionView.swift
│   │   │   ├── ExpenseCenter.swift
│   │   │   ├── ExpenseClaimView.swift
│   │   │   ├── ExpenseDetail.swift
│   │   │   ├── ExpenseSplitEditor.swift
│   │   │   ├── LedgerHealthView.swift
│   │   │   ├── MerchantCenter.swift
│   │   │   ├── CreditAccountView.swift
│   │   │   ├── CreditStatementView.swift
│   │   │   ├── HistoryView.swift
│   │   │   ├── EntryProjectRow.swift
│   │   │   ├── LedgerEditors.swift
│   │   │   ├── LedgerLabels.swift
│   │   │   ├── QuickEntrySheet.swift
│   │   │   └── StatementEditor.swift
│   │   ├── Planning/
│   │   │   ├── BillEditor.swift
│   │   │   ├── BudgetCenter.swift
│   │   │   ├── BudgetEditor.swift
│   │   │   ├── CashForecastView.swift
│   │   │   ├── CashOutlookView.swift
│   │   │   ├── IncomePlansView.swift
│   │   │   ├── PlanTabView.swift
│   │   │   ├── PlanView.swift
│   │   │   ├── PlanningEditor.swift
│   │   │   ├── PurchaseTrial.swift
│   │   │   └── SubscriptionsView.swift
│   │   ├── Savings/
│   │   │   ├── SavingsContent.swift
│   │   │   ├── SavingsGoalDetail.swift
│   │   │   ├── SavingsGoalEditor.swift
│   │   │   ├── SavingsHistoryRow.swift
│   │   │   ├── SavingsMoneyEditor.swift
│   │   │   └── SavingsTransferSection.swift
│   │   ├── Settings/
│   │   │   ├── ModelEditor.swift
│   │   │   ├── AppLockView.swift
│   │   │   ├── ModelProfileView.swift
│   │   │   ├── ModelSettingsView.swift
│   │   │   └── SettingsView.swift
│   │   ├── Wallet/
│   │   │   └── WalletTabView.swift
│   │   └── Wishlist/
│   │       ├── WishCheckout.swift
│   │       ├── WishDetail.swift
│   │       ├── WishEditor.swift
│   │       ├── WishImpactView.swift
│   │       ├── WishLabels.swift
│   │       ├── WishlistView.swift
│   │       └── WishMoneyEditor.swift
│   └── Assets.xcassets/
├── folioTests/
│   ├── Agent/
│   │   ├── AgentClassificationTests.swift
│   │   ├── AgentCoordinatorTests.swift
│   │   ├── AgentDecisionBackupTests.swift
│   │   ├── AgentDecisionTests.swift
│   │   ├── AgentFocusTests.swift
│   │   ├── AgentReadToolsTests.swift
│   │   ├── AgentReceiptSchemaTests.swift
│   │   ├── AgentReplayTests.swift
│   │   ├── AgentSessionTests.swift
│   │   ├── AgentTaskStoreTests.swift
│   │   ├── AgentTestLedger.swift
│   │   ├── BudgetQuestionTests.swift
│   │   ├── FinancialAnalysisTests.swift
│   │   ├── ModelCodecTests.swift
│   │   ├── ModelEndpointTests.swift
│   │   ├── ModelIntegrationTests.swift
│   │   ├── ModelPromptTests.swift
│   │   ├── ModelSessionTests.swift
│   │   ├── ModelTransportTests.swift
│   │   ├── ModelVaultTests.swift
│   │   ├── OutlookQuestionTests.swift
│   │   ├── QuestionLedgerTests.swift
│   │   ├── QuestionParserTests.swift
│   │   ├── QuestionPeriodTests.swift
│   │   ├── QuestionPlanTests.swift
│   │   ├── QuestionSessionTests.swift
│   │   ├── QuestionSketchTests.swift
│   │   ├── RulePhraseTests.swift
│   │   ├── RuleSchemaTests.swift
│   │   ├── RuleSessionTests.swift
│   │   ├── RuleSuggestionTests.swift
│   │   └── SmallSpendingAnalysisTests.swift
│   ├── FolioTests.swift
│   ├── SmallSpendingTests.swift
│   ├── Backup/
│   │   ├── BackupCipherTests.swift
│   │   ├── BackupLedgerRoundTripTests.swift
│   │   ├── BackupSafetyTests.swift
│   │   └── BackupSessionTests.swift
│   ├── Import/
│   │   ├── Samples/
│   │   ├── DelimitedReaderTests.swift
│   │   ├── ExampleStatementTests.swift
│   │   ├── ImportPlannerTests.swift
│   │   ├── LegacyCategoryTests.swift
│   │   ├── LegacyMigrationTests.swift
│   │   ├── LegacyReaderTests.swift
│   │   ├── ImportRegressionTests.swift
│   │   ├── ReconciliationTests.swift
│   │   ├── SavingsImportTests.swift
│   │   ├── StatementReaderTests.swift
│   │   └── XLSXReaderTests.swift
│   ├── Planning/
│   │   ├── CashForecastTests.swift
│   │   ├── CashOutlookTests.swift
│   │   ├── CashPlanTests.swift
│   │   ├── BudgetTests.swift
│   │   ├── BatchCorrectionTests.swift
│   │   ├── ExpenseTests.swift
│   │   ├── LedgerHealthTests.swift
│   │   ├── LedgerMonthFlowTests.swift
│   │   ├── MerchantTests.swift
│   │   ├── SubscriptionTests.swift
│   │   ├── PlanningWindowTests.swift
│   │   └── SpendingPlanTests.swift
│   ├── Savings/
│   │   ├── SavingsPlanTests.swift
│   │   └── SavingsTests.swift
│   ├── Wishlist/
│   │   ├── WishAllocationTests.swift
│   │   ├── WishCreditTests.swift
│   │   ├── WishImpactTests.swift
│   │   ├── WishlistTests.swift
│   │   └── WishPurchaseTests.swift
│   └── Persistence/
│       ├── TestDatabase.swift
│       ├── AppLockTests.swift
│       ├── LedgerMigrationTests.swift
│       ├── ManualEntryDraftTests.swift
│       ├── LedgerScaleTests.swift
│       ├── LocalLedgerTests.swift
│       ├── PlanningFlowTests.swift
│       ├── AmountTests.swift
│       ├── AccountTests.swift
│       ├── CreditAccountTests.swift
│       ├── CreditCycleTests.swift
│       ├── CreditLedgerTests.swift
│       ├── JournalTests.swift
│       ├── CorrectionsTests.swift
│       ├── DebtTests.swift
│       ├── LoanTests.swift
│       └── ImportAndReserveTests.swift
└── folioUITests/
    ├── AgentActionUITests.swift
    ├── AgentUITests.swift
    ├── BackupUITests.swift
    ├── FinanceUITests.swift
    ├── FolioUITests.swift
    ├── ImportUITests.swift
    ├── ModelUITests.swift
    ├── QuestionUITests.swift
    ├── RuleUITests.swift
    ├── SavingsUITests.swift
    └── WishlistUITests.swift
```

`docs` 通过 [XcodeGen 的 fileGroups](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#project) 显示在导航栏，不随 App 打包。建表脚本随 App 打包，测试从资源包读取同一份文件。App 和测试包都包含四份虚构账单，真实凭据和个人账单不会打包。

## 本地记账流程

用一笔虚构的支付宝消费验证从开账到撤销的全过程。可用现金在「资产」查看，今日支出在「总览」查看。

| 操作 | 可用现金 | 今日支出 | 核对内容 |
| --- | ---: | ---: | --- |
| 添加招商银行卡，期初余额填 10000 | ¥10,000.00 | ¥0.00 | 期初余额不计收入 |
| 在「总览 → 记一笔」选支出，输入 `10+6.80` 后点「=」，选餐饮、支付宝，备注瑞幸咖啡，保存 | ¥9,983.20 | ¥16.80 | 银行卡扣一次，支付宝只记渠道 |
| 终止并重启应用，点开今天的咖啡账单 | ¥9,983.20 | ¥16.80 | 账户、渠道、分类和备注都保留 |
| 在详情点「编辑」，只把分类改成购物，点「更新」 | ¥9,983.20 | ¥16.80 | 原账单保留，分类已变更 |
| 点「撤销这笔账单 → 确认撤销」再重启 | ¥10,000.00 | ¥0.00 | 在「账单」点「已撤销」可查看原单，无法二次撤销 |

**编辑限制**　未撤销的支出、收入、转账可以完整编辑，但有退款、已出账、已转分期或关联待付、储蓄、心愿、导入来源的流水受限。受限的有效收支仍可在详情点「改分类 → 保存」。借贷本金、收还款、退款和已撤销记录不提供编辑。具体写入规则见[本地文件与手记](database.md#本地文件与手记)。

**隐藏金额**　打开隐藏后仍可记新账。在「总览」和「账单」长按已有流水，确认菜单只提供「查看详情」，详情不显示金额且不能编辑。点「买前试算」后取消，金额应保持隐藏。主动显示金额后，再长按可编辑的流水，点「编辑账单」核对原金额。

**跨页验证**　在「记一笔」输入 `40+2.58`，填写备注 `Coffee`，直接点键盘工具栏的「保存」，今日支出应增加 ¥42.58。在「资产 → 设置」开启「隐藏金额」，回到「账单」切到上个月，再搜索 `coffee`，应能跨月查到这笔消费且金额仍隐藏。清除搜索后应留在上个月，点「下个月」回到本月。切换「收入」和「支出」检查筛选结果。

**账户内搜索**　从「资产」打开具体账户，在流水顶部下拉即可展开系统搜索框。输入「云闪付」可以按渠道查找与这张卡有关的转入和转出记录。

1. [LedgerSession](../../folio/App/LedgerSession.swift) 在启动时检查应用锁和设备保护状态，取得访问权限后打开文件，回到前台或日期变化时刷新。同一账本的读写交给 [LedgerStore](../../folio/Infrastructure/Persistence/LedgerStore.swift) 管理。
2. [快速记账](../../folio/Features/Ledger/QuickEntrySheet.swift) 的键盘支持算式，用 [Yuan](../../folio/Domain/Ledger/Yuan.swift) 将输入精确转换为分，区分实际扣款账户和支付渠道。开账可填零，收支与转账必须为正数。转账须选择两个不同的现金类账户。
3. [写入命令](../../folio/Infrastructure/Persistence/LedgerCommands.swift) 在一次写事务内核对请求、账户和开账日，写入操作、凭证、分录和分类，再过账。失败时回滚，撤销时追加反向凭证。
4. [快照查询](../../folio/Infrastructure/Persistence/LedgerQueries.swift) 在一次读取中返回账户、现金、今日支出和账单。保存成功后重新查询，读取失败时只能重读，避免重新记账。「总览」显示今天最近四笔有效流水。「账单」按月浏览，输入关键词可跨月搜索。筛选「支出」时包含退款，「转账」时包含还款。

## 余额核对实测流程

1. 从「资产 → 余额核对」选择银行卡。账面 ¥5,000，实际 ¥4,961.50。保存后显示少 ¥38.50，余额和收支统计保持原值。
2. 在[差额线索](../../folio/Features/Wallet/BalanceLeads.swift)中打开待核对凭证或账本流水，按实际情况补记。若补入核对时刻之前的一笔 ¥38.50 支出，复核应相符。核对后发生的支出只改变当前余额。
3. 若缺少真实流水，可以在核对页确认「按差额校准」。直接调整后余额为 ¥4,961.50，收支明细没有新增。再消费 ¥2，撤销调整后余额应为 ¥4,998，保留这笔真实消费。
4. [本机匹配](../../folio/Domain/Agent/BalanceSuggestions.swift)会检查账户、收支方向、时间和有效凭证。金额相同只作为线索。缺少可靠账户或交易时刻的凭证可能不会出现在候选中，仍可到待处理账单逐笔核对。外部模型排序遵循[单次授权](agent-providers.md)，取消或失败后仍可使用本机结果。

## 资金跟踪

从「资产 → 资金跟踪」登记冻结、预授权、已付押金、待结算消费和待入账收入。从原消费详情点「跟踪退款」。参见[不同阶段的金额变化](database.md#资金跟踪和正式结算)和[正式账单核销](imports.md#核销资金跟踪)。

[FundCommands](../../folio/Infrastructure/Persistence/FundCommands.swift) 在同一事务中处理资金占用和实际过账。[FundReconciliation](../../folio/Domain/Import/FundReconciliation.swift) 负责预览判断，单份和批量导入都会在写入时复核。可用 [FundTests](../../folioTests/Persistence/FundTests.swift) 的虚构账本快速验证。

## 信用账户实测流程

1. 添加招商银行卡，填写期初余额 ¥10,000。在「资产 → 花呗与信用卡」点「添加」，选择花呗，信用额度填 ¥2,000。核对账单日、还款日和默认还款账户。已有欠款可填入「期初欠款」，它将作为一条未出账项目。若要补录一份过去的账单，请把开账日设置在该期出账日或之前。
2. 在花呗详情点「记消费」，输入便利店 ¥68.40。也可从「总览 → 记一笔」选择花呗账户。此时现金仍是 ¥10,000，今日支出 ¥68.40，未出账为 ¥68.40。
3. 拿到实际账单后，点「核对出账」。按实际日期和明细核对，可填写实际金额比对。留空时使用所选项目的合计。点「确认出账」后，本期应还 ¥68.40，现金和消费保持原值。
4. 在「已出账单」打开这期账单，点「记一笔还款」。测试中先登记 ¥20，重启后现金 ¥9,980，剩余应还 ¥48.40。再选择「填入全部应还」，保存后现金 ¥9,931.60，信用欠款为零。今日支出仍是 ¥68.40。
5. 记错还款时，在还款记录点开详情并撤销。出账选错时，在从未记录过还款的最新账单里点「重新核对本期出账 → 确认撤回」，重新选择明细。需要转分期时，先看[分期与借贷](#分期与借贷)。现金类退款可从导入的待确认记录关联原消费。
6. 花呗或信用卡原路退款到账后，打开原支出点「登记原路退款」，填入部分或全部可退金额和退款时间。也可以从导入的待确认流水选原消费。若已登记过，选择关联已有退款。点开退款详情可单独撤销，导入凭证会重新待核对。所有操作只更新本机记录。

[设置修改](../../folio/Infrastructure/Persistence/AccountSettings.swift)只改变名称、额度、账期和默认付款账户。已有账单沿用确认的日期。收支、还款和冲销的具体记账约定见[信用账户过账](database.md#花呗和信用卡的本地过账)。

## 资金计划实测流程

1. 新建一张工资卡，期初余额填 ¥10,000。进入「规划 → 资金计划 → 设置」。发薪周期选「仅下次」，下次发薪选 25 天后，应急金填 ¥3,000，基本生活费按天填 ¥70。
2. 在「添加待付」中填写房租 ¥5,000，日期选今天，开启每月重复。「资产」显示可用现金 ¥10,000。「总览」显示「扣完待付还剩」¥5,000，「发薪前还能花」¥2,000，25 天日均 ¥80。
3. 打开「买前试算」，输入 ¥500。现金付款后预计可支配 ¥1,500，日均 ¥60，基本生活费差 ¥250。已添加花呗或信用卡时，可切换到对应账户查看预计还款日。本期要还且指定了还款卡时会检查该卡余额。关闭后没有新增消费。
4. 实际交租后点「总览」最近待付或「资金计划」内的房租明细登记。现金减至 ¥5,000，今日支出增加 ¥5,000，可支配仍是 ¥2,000。也可从「总览 → 记一笔」录入支出，核对后勾选同额待付。候选项不会自动选中。若已经记过房租，直接关联已有支出即可。记错时在账单详情撤销，或仅解除关联。
5. 单次发薪日、应急金、基本生活费、后续信用预留和跳过当期待付的计算规则见[周期和固定支出](database.md#周期和固定支出)。试算只用当前快照。新增或修改计划不会发起支付。

## 收入和现金流预测

1. 打开「规划 → 资金计划 → 收入计划」，新增月薪，填预计金额和首次到账日。兼职和奖金可标为浮动。计划与发薪日设置独立，保存后首页余额、可支配和储蓄额度保持原值。
2. 通过「添加待付」登记房租等固定支出。收入和待付都支持单次、每周、每月、每季度和每年。需要改周期时，从要变更的那期起停止重复，再添加新计划。
3. 打开[现金流预测](../../folio/Features/Planning/CashOutlookView.swift)，切换 30、60、90 天。展开收付日核对账单和还款，切换浮动收入或查看收入推迟的结果。详见[缺口和压力算法](agent-finance.md#未来现金流和还款压力)。
4. 工资到账后，优先在「核对收入」关联已有流水。未记过时选「登记新收入」，按实际金额、账户和时间确认。打开这笔收入详情可以解除关联。撤销真实收入会同时恢复未停止的期次。

## 拆分与回款

在「账单」点一笔支出，进入「拆分、代付与报销」。也可以从右上角「… → [拆分与回款](../../folio/Features/Ledger/ExpenseCenter.swift)」查看所有待收和已结清记录。

1. 为一张小票[添加多行](../../folio/Features/Ledger/ExpenseSplitEditor.swift)，个人份额分别选分类与项目。聚餐可先按人数均分，再调整每个人的金额。不能整除的分从第一份开始依次分配。垫付的份额填人名或报销单位，可记预计收回日期。
2. 收到钱后点对应的[待收项](../../folio/Features/Ledger/ExpenseClaimView.swift)。已有到账记录就关联已有流水，未记过才登记到账。可以多次部分收回。一笔到账对应一个份额。对方少付或公司只报销一部分时，可以继续跟踪余额，或确认转为自己承担，也可恢复待收。
3. 在「资产」核对待收和净资金。回款前后可用现金按实际银行流水变化，详见[金额示例](database.md#消费归属与回款)。folio 记录报销进度，不向公司提交申请。

## 开账与迁移

新账本从首页进入[开账向导](../../folio/Features/Home/OpeningGuide.swift)。依次添加现金类账户、核对信用欠款、选择收入与支出计划、查看当前金额。只需先建立一个收付款账户，其他步骤可以稍后补齐。每次保存沿用现有编辑器的写入流程，离开向导后账户和计划仍会保留。已有账本可在「资产 → 设置」重新打开向导或直接迁移。向导从第一步开始，已保存的账户无需再添加。

「账单 → … → 迁移历史账单」进入[历史账本迁移](../../folio/Features/Import/LegacyMigrationView.swift)。[预览](../../folio/Features/Import/LegacyPreviewView.swift)按范围选择流水，[映射](../../folio/Features/Import/LegacyMappingView.swift)允许统一调整或单独指定付款账户。[本机规划器](../../folio/Domain/Import/LegacyPlanner.swift)给出历史归属、核对候选、汇总与余额变化。新账本快照到达时，需重新确认关联或独立记账的选择。详见[格式限制和核对样例](imports.md#迁移历史账单)。

## 整理历史账单

从「账单」右上角「…」进入以下工具。

- **合并查看**。在「拆分与回款 → 合并多笔消费」选择 2 至 100 笔付款，填写名称。点进合并组可查看各原单或解除合并。原付款分别归入实际发生日的预算。
- **[批量修正](../../folio/Features/Ledger/BatchCorrectionView.swift)**。筛选普通支出后可修改分类、项目或指定商户，预览差异再确认。导入记录保留原凭证。换付款账户仅限符合开账时间、可用余额、对账与关联限制的手工现金支出。撤销时若有一笔已发生冲突，整批保持现状。
- **[商户管理](../../folio/Features/Ledger/MerchantCenter.swift)**。在本机识别支付渠道前缀和门店后缀。核对来源、原名与归一名称后确认，可解除别名。脱敏名称和通用词不会自动归并。
- **[账本健康检查](../../folio/Features/Ledger/LedgerHealthView.swift)**。核对账面余额、负债、退款、拆分和今日支出，另列疑似重复、未核销、到期和逾期事项。点进原单或对应页面核对，扫描过程只读。

## 预算与订阅

1. 在「规划 → 资金计划 → [预算管理](../../folio/Features/Planning/BudgetCenter.swift)」设一个月度总预算，再选「餐饮」设置分类额度。周期可选自然周、自然月、发薪周期或自定义日期。发薪日默认取当前月度设置，预算保存后独立沿用该日号。
2. 在支出详情指定[所属项目](../../folio/Features/Ledger/EntryProjectRow.swift)，如「旅行」。给旅行设置项目预算，还可选择「旅行」和「餐饮」同时筛选。一次 50 元的午餐可以使四个预算各用掉 50 元，账本里仍只有一笔 50 元的消费。退款按原消费日冲回。
3. 在预算详情核对消费明细和剩余日均。已用比例超过时间进度至少 10 个百分点，或已用完、已超支时，总览显示提醒。查看[建议依据](agent-planning.md#消费预算建议与本期调整)后可确认本期调整，也可以手动修改或恢复常规额度。归档后停止跟踪。
4. 在「规划 → 资金计划 → [订阅与续费](../../folio/Features/Planning/SubscriptionsView.swift)」可选已有周期待付，也可新增。支持每周、每月、每季度、每年，提前 0 至 30 天在应用内提醒。核对时优先关联已记的扣款，缺少流水时再记一笔。跳过本次会推进到下次。
5. 同一商户、账户和金额最近三笔合格消费符合固定周期、下次日期尚未过去时，显示待确认候选。未确认前不会创建待付。自动续费开关只记录商户状态，实际开通和退订需在商户处办理。停止跟踪时可以保留原待付。
6. 在「管理续费与提醒」选「从下次起修改扣款安排」可改金额、日期、周期和预计扣款账户。旧扣款保留原价。遇逾期或已提前处理的后续期次时，先核对待付再变更。

## 储蓄、心愿与备份

在「规划 → 储蓄」建目标，选择原卡预留或关联已有转账。也可从转账详情进入。已预留的钱换卡只改变存放账户，只有新增部分会减少可支配金额。详见[储蓄核对步骤](savings.md)。

从试算带入目标价，收藏后手动预留，或者确认本地分配建议。新记购买与关联现有支出共用 [WishPurchases](../../folio/Infrastructure/Persistence/WishPurchases.swift) 的校验和预留转换。详见[心愿单实测](wishlist.md)。

[备份与恢复](backup.md)说明独立密码、文件校验、整库覆盖和恢复副本的保留范围。恢复成功后重建导航并从数据库重新读取，原来的表单不会继续提交。

## 新功能放在哪里

| 目录 | 负责什么 | 首个落地场景 |
| --- | --- | --- |
| `App/` | 组合依赖、账本会话、启动恢复和外观 | 启动时打开本地库，失败时保护原始文件 |
| `Domain/Ledger/` | 账户与记账规则，保持纯 Swift | [AccountKind](../../folio/Domain/Ledger/AccountKind.swift) 定义账户性质和可否纳入现金 |
| `Domain/Planning/` | 资金规划和纯计算 | [SpendingPlan](../../folio/Domain/Planning/SpendingPlan.swift) 接收已核对快照，返回未还本金、本期应还、额外预留、预计现金余量和可支配金额 |
| `Domain/Savings/` | 储蓄目标、存放账户、转账分配与月度建议 | [SavingsBook](../../folio/Domain/Savings/SavingsBook.swift) 计算可用额度，确认后由 [SavingsCommands](../../folio/Infrastructure/Persistence/SavingsCommands.swift) 在事务内复核并写入 |
| `Domain/Wishlist/` | 心愿状态、目标与预留上限、优先级和日期排序 | [WishAllocation](../../folio/Domain/Wishlist/WishAllocation.swift) 生成待确认的预留或释放建议 |
| `Application/` · 按需创建 | 一次用户意图对应一个用例，负责权限、事务范围、读写顺序和重试 | `RecordTransaction`、`SettleDebt`、`BuildHomeSnapshot` |
| `Infrastructure/Persistence/` | 迁移、数据库连接、参数绑定、查询及快照映射 | 从过账视图读取业务输入，精确处理缺失、冲销和错误 |
| `Infrastructure/Backup/` | 文件加密、隔离校验、整库恢复与损坏原库保护 | [LedgerBackup](../../folio/Infrastructure/Backup/LedgerBackup.swift) 创建快照并预检，确认后再替换本地账本 |
| `Infrastructure/Import/` | 本地文件解析和字段标准化 | [StatementReader](../../folio/Infrastructure/Import/StatementReader.swift) 将 CSV、TSV 和 XLSX 转为统一的来源事件 |
| `Domain/Import/` | 只读决策、候选匹配、核对条件 | [ImportPlanner](../../folio/Domain/Import/ImportPlanner.swift) 给出入账、关联、待确认、重复或跳过的建议 |
| `Features/Design/`、`Features/Home/` | 共享样式、导航和总览 | [FolioDesign](../../folio/Features/Design/FolioDesign.swift) 定义标签页与组件。[ContentView](../../folio/Features/Home/ContentView.swift) 切换首次引导和四个标签页，各页独立管理导航路径，共用录入弹窗 |
| `Features/Ledger/`、`Features/Wallet/` | 账单和资产 | [账单](../../folio/Features/Ledger/ActivityTabView.swift) 负责月度汇总、筛选和搜索。[资产](../../folio/Features/Wallet/WalletTabView.swift) 提供账户列表和[设置](../../folio/Features/Settings/SettingsView.swift)入口。记账、编辑、撤销与信用账期页面在 `Ledger` |
| `Features/Planning/`、`Features/Savings/`、`Features/Wishlist/` | 资金计划、储蓄和心愿单 | [规划](../../folio/Features/Planning/PlanTabView.swift) 在三个页面间切换。资金计划负责周期、待付与试算，储蓄负责预留、转存和取出，心愿单负责收藏、攒钱与登记购买 |
| `Features/Import/`、`Features/Backup/` | 文件导入与备份恢复 | `Import` 负责文件选择、预览、核对和撤销批次，`Backup` 负责整库备份与恢复 |
| `folioTests/` 与 `folioUITests/` | 分开验证领域规则、实际数据库约束和用户操作 | 新增功能时补同名场景测试，优先写一笔正常操作、一笔失败回滚和一次重试 |

只为已有实现创建目录。资金规划计算和账本模型不依赖 SwiftUI、SQLite 或网络。页面只触发业务动作和展示结果，不能自行拼接 SQL 或再算一次余额。工程通过 Swift Package Manager 固定 [GRDB 7.12.1](https://github.com/groue/GRDB.swift/releases/tag/v7.12.1)。同一份账本共用一个 DatabaseQueue，连接创建时启用外键和递归触发器。现有 `TestDatabase` 只用于测试，在内存库执行固定样例，不能作为用户输入的写入接口。

## 导入和异常确认

系统分享由扩展写入 App Group。主应用回到前台后，按[共享收件箱流程](share-inbox.md)在本机处理。

1. [导入中心](../../folio/Features/Import/ImportCenter.swift) 从系统文件选择器接收 URL。读取期间持有访问权限。只读预览通过 [ImportQueries](../../folio/Infrastructure/Persistence/ImportQueries.swift) 获取同一份账本快照。
2. 再次选择账户、分类、跳过或留待确认时重新计算预览。用户确认后，[ImportCommands](../../folio/Infrastructure/Persistence/ImportCommands.swift) 在同一写事务中复核结果并复用日常过账。部分行失败会回滚整批。
3. [ImportResolution](../../folio/Infrastructure/Persistence/ImportResolution.swift) 重新校验待确认状态、来源版本和凭证依赖。只有核对通过才关联或过账。[ImportUndo](../../folio/Infrastructure/Persistence/ImportUndo.swift) 负责整批撤销和冲销后的来源恢复。
4. [小额消费](../../folio/Domain/Ledger/SmallSpending.swift) 从已过账凭证按原价筛选、扣除退款，按商户或一级分类汇总，支持今天和近 30、60、90 天。只把用户设定的单笔上限存入偏好设置。

[按四份虚构账单逐步复核导入、退款和撤销](imports.md#用四份虚构账单试一次)

## 分期与借贷

在「资产 → 分期与借贷 → 新增分期或借贷」选择类型。花呗和信用卡也可以从账户里的「本卡分期」进入。所有收付款都需要用户确认，folio 不会代替用户转账或向金融机构发出还款指令。

| 操作 | 登记方式 | 现金与收支 |
| --- | --- | --- |
| 消费分期 | 选择一笔未出账消费，转入全部未还本金 | 原支出保留，信用额度继续占用，不再按原还款日重复预留 |
| 账单分期 | 在已出账单点「剩余应还转分期」，转入扣除已还款和退款后的余额 | 保留账单原金额、真实还款和转入金额，转分期当日没有现金变化 |
| 消费贷款、个人借入 | 填写实际放款日期、到账账户和合同本金 | 现金与负债同步增加，本金不计收入。购买商品时另记一次消费 |
| 个人借出 | 选择实际转出账户，登记本金和约定收款日期 | 现金减少、应收增加，本金不计消费。收回本金时也不计收入 |

[合同排期](../../folio/Domain/Ledger/Financing.swift)按月均分本金、总利息和总费用，尾差留到末期。首期是 1 月 31 日时，后两期取 2 月最后一天和 3 月 31 日。信用分期支持 2 至 360 期，其他合同支持 1 至 360 期。请按真实合同填写金额。当前不根据年化利率推算银行的等额本息、浮动利率或不规则还款表。

[可支配金额](database.md#分期和首页双金额)默认保护本期和所有逾期未还本息费。登记合同时也可以选最近 N 期或全部剩余本金。没有约定日期的单期个人借入会全额预留。借出款不会提前计入可用现金。

打开合同可执行以下操作。

- **按期还款或收款**　按时间顺序逐期分配，每期先抵利息、费用，再抵本金。允许分次和跨期。支付 1,020 元，其中本金 1,000 元、利息 20 元，现金减少 1,020 元，负债减少 1,000 元，支出只增加 20 元。
- **提前还本金**　只冲减本金，保留原定息费。若要连同剩余费用一次结清，改选「结清」。
- **结清**　按实际报价填写剩余利息和费用，支持减免和追加费用。信用分期收到原路退款后，已冲清本金且剩余息费全免时，填两个 0 可登记减免，不产生付款流水。
- **撤销**　从最近一笔开始，按原分录和费用调整恢复。撤销所有有效收付款和减免后才能撤销合同。信用分期恢复原消费或账单的还款安排，独立借贷同时冲回放款或转出本金。

[分期与借贷写入](../../folio/Infrastructure/Persistence/FinancingContracts.swift)和[结算](../../folio/Infrastructure/Persistence/FinancingPayments.swift)在同一账本事务内核对来源、余额和未还金额。导入明确标注借贷的账单时先核对，可以关联已有同账户、同日、同向、同额的资金流水。仅凭通知或账单不会自动创建合同。

## 应用锁与中断恢复

**解锁条件**　在「资产 → 设置 → 应用锁」开启或关闭都需要通过[系统身份验证](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication)。[应用锁](../../folio/App/AppLock.swift)默认关闭，只保存开关。冷启动、进入后台、锁屏或手动锁定后，点「解锁账本」重新验证。取消、验证失败或者回调到达前再次进入后台，都不会放行。应用锁控制本机访问，导出的备份仍有独立密码。

**后台行为**　即使应用锁关闭，[窗口遮罩](../../folio/App/ScenePrivacy.swift)也会在窗口失去焦点时盖住记账页、弹窗及详情，保护[任务切换器预览](https://developer.apple.com/library/archive/qa/qa1838/_index.html)。短暂离开焦点保留会话，进入后台才按设置上锁。上锁后会清除账本快照、AI 预览、操作授权和收件箱预览，暂停邮箱、支付通知、快捷指令及自动入账。分享扩展仍可接收受保护的文件，解锁后再处理。错过的系统通知无法回读，可用正式账单补漏。

**本机草稿**　每本账保留一份[手动记账草稿](../../folio/Infrastructure/Persistence/ManualEntryDraft.swift)。新建支出、收入或转账时填写金额、分类或备注即可暂存。下拉关闭或意外退出后，再点记账可以继续、丢弃或稍后处理。明确取消、保存成功或更换账本绑定后会清理。编辑旧账、语音预填、隐藏金额及练习账本不使用草稿。文件受设备数据保护，写入采用原子替换，存放在排除备份的本机工作区。

**重复与中断**　恢复时沿用原请求编号。已提交的请求自动清理，已结清或变更的待付不能直接另记一笔。并发保存遇到占用会提示先核对，重新打开前等待旧连接关闭。账单导入在写入时重查预览，AI 操作按已入账回执恢复。没有确认的 AI 建议不会因重启自动执行。

[应用锁测试](../../folioTests/Persistence/AppLockTests.swift)使用模拟验证结果。[草稿测试](../../folioTests/Persistence/ManualEntryDraftTests.swift)核对重复提交、失效绑定与待付变化。[界面测试](../../folioUITests/FolioUITests.swift)模拟未保存就终止 App、重新启动并继续填写。面容 ID、锁屏、切换器预览和真实账单留给[真机验收](device-checklist.md)。

## 大账本与月末验证

[LedgerScaleTests](../../folioTests/Persistence/LedgerScaleTests.swift) 默认只生成 100 笔虚构流水。在 Xcode 的 Scheme → Test 中设置环境变量 `FOLIO_SCALE_TEST=1`，单独运行该测试可重现完整规模。在测试日志里搜索 `FOLIO_SCALE` 查看分段耗时。测试结束后会移除临时账本。

同一个工资卡账户分三批迁入 2015 至 2024 年的虚构 iCost 账单。每批完成后关闭并重新打开数据库。解析、预览、写入和重复预览只处理该批，快照、搜索、小额消费和健康检查读取累计账本。下表是 iPhone 16e 模拟器、iOS 26.3.1、Debug 构建的一次测量，单位为毫秒，未计入界面绘制时间。

| 累计笔数 | 本批新增 | 解析 | 预览 | 写入 | 重开库 | 完整快照 | 搜索 | 小额与健康检查 | 重复预览 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 3,000 | 3,000 | 152 | 166 | 891 | 6 | 101 | 16 | 9 | 97 |
| 5,000 | 2,000 | 103 | 114 | 799 | 6 | 178 | 28 | 26 | 72 |
| 10,000 | 5,000 | 257 | 272 | 1,830 | 6 | 369 | 51 | 62 | 167 |

优化前最后一批写入用时 7,619 毫秒，完整快照 954 毫秒，搜索 94 毫秒。写入时复用预编译语句，查询时逐行解码，搜索时按需匹配原始商户、标签等字段。测试校验金额与笔数，耗时只用于对照。

**余额与恢复**　2018 年 1 月 1 日开账时有 5,000 元。之前的 3,000 笔只计历史收支，之后的 7,000 笔净增 47,460 元。万笔加密备份导出用时 1.07 秒，恢复到空账本用时 1.21 秒。恢复后现金为 52,460 元，保留 3 个迁移批次，重新预览全部 10,000 笔均判重。

**中断与重试**　[通知记账](../../folioTests/Import/NoticePostingTests.swift)模拟账本已写入、队列尚未保存的情况。重试后只保留一次扣款和一次授权用量，并清除对应待处理标记。[备份往返](../../folioTests/Backup/BackupLedgerRoundTripTests.swift)模拟迁移第二行出错、错误密码和恢复后撤销，核对原账本及恢复前的安全副本。

**跨月核对**　[LedgerMonthFlowTests](../../folioTests/Planning/LedgerMonthFlowTests.swift) 从 5,000 元现金和 120 元花呗欠款开始。导入旧账、记录日常支出后，微信账单匹配已有的 28.50 元午餐，补记 8 元公交费。月底核对差额归零，现金 4,940 元，月支出 128 元，花呗应还 188 元。下月预留 1,200 元房租和还款后可支配 3,552 元。预计工资 8,000 元只进入预测，按期到账时预计余额为 11,552 元。偿还花呗后现金降至 4,752 元，欠款归零，可支配仍为 3,552 元。

## 在工程根目录验证

执行以下命令检查空库。预期版本为 `20`，完整性检查为 `ok`，外键检查不返回行。

```sh
(
    printf 'PRAGMA foreign_keys=ON; PRAGMA recursive_triggers=ON; BEGIN IMMEDIATE;\n'
    cat folio/Infrastructure/Persistence/Migrations/*.sql
    printf '\nCOMMIT; PRAGMA user_version; PRAGMA integrity_check; PRAGMA foreign_key_check;\n'
) | sqlite3 -bail :memory:
```

调整文件目录或 `project.yml` 后重新生成工程。只改已有 Swift 内容可直接使用 Xcode 构建。

模拟器无需设置开发团队。真机调试按[本机签名](../../Config/README.md)配置一次，Debug 和 Release 都会读取 Git 忽略的 `Config/Signing.local.xcconfig`。团队信息保存在本机，重新生成工程后依然有效。

```sh
xcodegen generate
```

在 Xcode 选择本机已有的 iPhone 模拟器，运行 Product → Test。以下命令以 iPhone 17 为例，按实际安装的模拟器替换型号。[系统「文件」往返测试](backup.md#验证入口)需要单独启用。

```sh
xcodebuild -project folio.xcodeproj -scheme folio -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO test
```

| 想复核的结果 | 测试文件 |
| --- | --- |
| 商户范围、跨版本额度、退后台、撤销与重导 | [规则约束](../../folioTests/Agent/RuleSchemaTests.swift) · [会话测试](../../folioTests/Agent/RuleSessionTests.swift) · [界面测试](../../folioUITests/RuleUITests.swift) |
| 建议和原单对应、手选证据、忽略和撤权 | [分组定位](../../folioTests/Agent/AgentFocusTests.swift) · [分类习惯](../../folioTests/Agent/RuleSuggestionTests.swift) · [模型建议](../../folioUITests/ModelUITests.swift) |
| 模型接入、账单摘要、撤权和异常 | [协议](../../folioTests/Agent/ModelCodecTests.swift) · [传输](../../folioTests/Agent/ModelTransportTests.swift) · [端到端](../../folioTests/Agent/ModelIntegrationTests.swift) · [会话](../../folioTests/Agent/ModelSessionTests.swift) · [界面](../../folioUITests/ModelUITests.swift) |
| 本机工具选择、证据冲突、任务恢复和金额隐藏 | [引擎测试](../../folioTests/Agent/AgentCoordinatorTests.swift) · [会话测试](../../folioTests/Agent/AgentSessionTests.swift) · [界面测试](../../folioUITests/AgentUITests.swift) |
| 备份、替换保护、跨版本和恢复失败 | [备份验证清单](backup.md) · [系统文件交互](../../folioUITests/BackupUITests.swift) |
| 原卡预留、关联转账、取出和重复导入 | [储蓄核对步骤](savings.md) · [银行流水](../../folioTests/Import/SavingsImportTests.swift) · [界面测试](../../folioUITests/SavingsUITests.swift) |
| 心愿分配、购买关联、信用还款和撤销 | [心愿核对步骤](wishlist.md) · [界面测试](../../folioUITests/WishlistUITests.swift) |
| 样例文件、入账、重放、部分退款和整批撤销 | [ExampleStatementTests.swift](../../folioTests/Import/ExampleStatementTests.swift) |
| iCost 和鲨鱼记账迁移 | [文件解析](../../folioTests/Import/LegacyReaderTests.swift) · [分类](../../folioTests/Import/LegacyCategoryTests.swift) · [开账、跨来源关联、余额与撤销](../../folioTests/Import/LegacyMigrationTests.swift) |
| 编码、Excel 工作簿、金额、币种和表头 | [文本](../../folioTests/Import/DelimitedReaderTests.swift) · [工作簿](../../folioTests/Import/XLSXReaderTests.swift) · [流水标准化](../../folioTests/Import/StatementReaderTests.swift) |
| 重复、冲突、跨来源关联、异常确认和失败回滚 | [预览](../../folioTests/Import/ImportPlannerTests.swift) · [核对](../../folioTests/Import/ReconciliationTests.swift) · [回归](../../folioTests/Import/ImportRegressionTests.swift) |
| 小额消费、历史补录、上限与导入界面 | [小额统计](../../folioTests/SmallSpendingTests.swift) · [导入交互](../../folioUITests/ImportUITests.swift) |
| 固定与滚动周期、可支配金额、信用试算与缺口 | [周期](../../folioTests/Planning/PlanningWindowTests.swift) · [试算](../../folioTests/Planning/CashPlanTests.swift) |
| 预计收入、跨期还款与现金缺口 | [收支和预留](../../folioTests/Planning/CashOutlookTests.swift) · [本机问答](../../folioTests/Agent/OutlookQuestionTests.swift) · [跨日核对](../../folioTests/Import/ImportPlannerTests.swift) |
| 多维预算、续费和小额消费 | [预算进度与确认](../../folioTests/Planning/BudgetTests.swift) · [订阅核对与停止](../../folioTests/Planning/SubscriptionTests.swift) · [本机问答](../../folioTests/Agent/BudgetQuestionTests.swift) |
| 拆分、回款和账本整理 | [代付、报销与退款](../../folioTests/Planning/ExpenseTests.swift) · [批量修正与撤销](../../folioTests/Planning/BatchCorrectionTests.swift) · [商户归一](../../folioTests/Planning/MerchantTests.swift) · [健康检查](../../folioTests/Planning/LedgerHealthTests.swift) |
| 付款前后金额、重复待付、关联与撤销、重试和预留 | [PlanningFlowTests.swift](../../folioTests/Persistence/PlanningFlowTests.swift) |
| 初次建库、旧版迁移、再次打开、拒绝不兼容或损坏的账本 | [LedgerMigrationTests.swift](../../folioTests/Persistence/LedgerMigrationTests.swift) |
| 输入金额、精度和边界 | [AmountTests.swift](../../folioTests/Persistence/AmountTests.swift) |
| 快速记账键盘、改分类、完整编辑、磁盘持久化、并发重试、失败回滚、转账与撤销 | [LocalLedgerTests.swift](../../folioTests/Persistence/LocalLedgerTests.swift) |
| 花呗与信用卡的额度、短月、跨年、选账、部分还款和撤销 | [开户](../../folioTests/Persistence/CreditAccountTests.swift) · [日期](../../folioTests/Persistence/CreditCycleTests.swift) · [对账](../../folioTests/Persistence/CreditLedgerTests.swift) |
| 开账、快速记账、重启、隐私遮罩、改分类、撤销、收入、转账、信用账单与还款 | [FolioUITests.swift](../../folioUITests/FolioUITests.swift) |
| 预留策略、已攒金额、生活费保护、溢出与缺失 | [SpendingPlanTests.swift](../../folioTests/Planning/SpendingPlanTests.swift) |
| 储值、钱包、冻结、未知余额 | [AccountTests.swift](../../folioTests/Persistence/AccountTests.swift) |
| 借贷平衡、禁止篡改、冲销及失败重试 | [JournalTests.swift](../../folioTests/Persistence/JournalTests.swift) |
| 跨开账日、暂挂清分、退款和二级分类 | [CorrectionsTests.swift](../../folioTests/Persistence/CorrectionsTests.swift) |
| 跨期还款、提前结清、费用减免与预留恢复 | [DebtTests.swift](../../folioTests/Persistence/DebtTests.swift) |
| 亲友借入借出、消费贷款、部分收还 | [LoanTests.swift](../../folioTests/Persistence/LoanTests.swift) |
| 信用分期、借贷、本息费、收还款、退款与撤销 | [FinancingTests.swift](../../folioTests/Persistence/FinancingTests.swift) |
| 多来源去重、授权、撤销和预留上限 | [ImportAndReserveTests.swift](../../folioTests/Persistence/ImportAndReserveTests.swift) |

测试不访问真实支付账户。Debug 构建的 UI 测试用 `FOLIO_TEST_LEDGER` 传入随机 UUID 选择独立临时库，同一用例重启时复用该文件。在此前提下，`FOLIO_TEST_STATEMENT` 可传入合成文件，经临时文件走正式解析与记账流程，方便重复运行。Release 构建没有这两个入口。首次构建需要 Xcode 解析已锁定的 GRDB 依赖。模拟器使用合成账本验证升级。真机锁屏、实际历史账本和不同来源的真实脱敏文件兼容性还需单独验证。
