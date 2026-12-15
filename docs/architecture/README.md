# folio · 账本与工程设计

从这些场景开始读。

| 想了解什么 | 对应设计 | 可运行的依据 |
| --- | --- | --- |
| 怎样备份、换机和撤回一次恢复 | [备份与恢复](backup.md) | [跨账本恢复](../../folioTests/Backup/BackupLedgerRoundTripTests.swift) · [异常文件与中断](../../folioTests/Backup/BackupSafetyTests.swift) |
| 同一笔钱能留给哪些心愿，购买和撤销后会怎样 | [心愿单](wishlist.md) | [预留与分配](../../folioTests/Wishlist/WishAllocationTests.swift) · [信用购买](../../folioTests/Wishlist/WishCreditTests.swift) · [界面测试](../../folioUITests/WishlistUITests.swift) |
| 如何导入四份账单，核对异常并撤销 | [导入试用](imports.md#用四份虚构账单试一次) | [文件读取与余额测试](../../folioTests/Import/ExampleStatementTests.swift) · [界面测试](../../folioUITests/ImportUITests.swift) |
| 每天几笔小额支出，一个月加起来有多少 | [小额消费](imports.md#看清小额消费) | [分组与退款计算](../../folio/Domain/Ledger/SmallSpending.swift) · [统计测试](../../folioTests/SmallSpendingTests.swift) |
| 发薪前还有多少钱可以用，已买的东西会不会扣两次 | [资金计划实测流程](swift.md#资金计划实测流程) | [可支配金额与试算](../../folio/Domain/Planning/CashPlan.swift) · [跨账户测试](../../folioTests/Persistence/PlanningFlowTests.swift) |
| 怎样核对花呗或信用卡账单，分次还款和纠错 | [信用账户实测流程](swift.md#信用账户实测流程) | [账期规则](../../folio/Domain/Ledger/CreditCycle.swift) · [账户与账单测试](../../folioTests/Persistence/CreditLedgerTests.swift) |
| 记了一笔咖啡钱，重启后能否查到和撤销 | [本地记账流程](swift.md#本地记账流程) | [界面测试](../../folioUITests/FolioUITests.swift) · [磁盘读写测试](../../folioTests/Persistence/LocalLedgerTests.swift) |
| 支付宝和银行卡各提醒了一次，为什么只记一笔 | [账本、来源与核对](database.md#从两个提醒到一笔消费) | [来源关联与退款测试](../../folioTests/Import/ReconciliationTests.swift) |
| 一台 ¥15,000 的电脑分 24 期，为什么今天还可以花的钱会变 | [分期和首页双金额](database.md#分期和首页双金额) | [计算规则](../../folio/Domain/Planning/SpendingPlan.swift) · [还款测试](../../folioTests/Persistence/DebtTests.swift) |
| 新增一个页面、支付来源或数据库版本，代码放哪里 | [Swift 工程结构](swift.md) | [工程配置](../../project.yml) · [SQLite 初始迁移](../../folio/Infrastructure/Persistence/Migrations/001_initial.sql) |

## 第一版设计范围

一个人共用一本账。项目、标签和二级分类提供不同视角。数据优先保存在设备上，首版按人民币分核算。消费、账户余额和资金预留各自有唯一的数据来源。

- **消费与余额**从已过账分录汇总。收款人、支付渠道、资金账户各自独立。
- **债务与现金流**从未结清的本金、利息和费用推导。账单总额用于对账。现金预测不把未到账工资当作已有现金。
- **心愿与还款预留**只影响可安排金额。每次增加和释放都留记录。当前逐次确认，未来自动攒钱和自动释放需分别授权。
- **操作权限**由本地应用核对。模型只能提出有明确参数的操作请求。商户名、账单内容和模型输出都不具备执行权限。

## 当前工程能验证什么

打开 `folio.xcodeproj`，选择 `folio` 运行。首次启动展示空账本。添加银行卡、数字钱包、现金或余额类资金，输入开账日期和期初余额。点首页的「+」记录支出、收入或转账。从「全部账单」按备注、分类、渠道或账户查找，在详情里确认撤销。撤销保留原记录，只影响本地账本。

添加花呗或信用卡后，首页同时展示可用现金、信用欠款和今日支出。选择实际付款的信用账户记消费，在账户详情核对出账，在对应账单下记录已经发生的还款。支持全额和部分还款。信用额度不计入可用现金。普通转账不会冲抵欠款。

首页主数字是本期可支配金额，预计现金余量列在下方。点卡片标题进入「资金计划」，可以设置发薪日、应急金和基本生活费，管理一次性或按月重复的待付支出。已记过的支出可以直接关联。点「试算一笔」可比较现金、花呗和信用卡，不会产生流水。

点首页「+」左侧的导入图标，从「文件」选择一份本地账单。先在预览中确认实际收付款账户，再决定哪些入账、哪些留待核对。支付宝和银行都记录了一杯咖啡时，可在同一笔账下看到两个来源。首页「小额消费」按近 30 天的净支出展示商户占比。

在「试算一笔」点「先放进心愿单」，或从首页、资金计划进入「心愿单」。支持手动预留和释放、多个心愿的分配建议、可选冷静期、登记购买或关联已有支出。消费撤销后，原来的心愿预留会恢复。

在「备份与恢复」里将整本账加密导出到系统「文件」。更换设备时可校验备份，确认后整本恢复。恢复前的账本会留一份本地加密副本。忘记密码无法解密，请分开保管。

账单日和还款日由用户设置，出账和还款均需确认。应用不会发起真实扣款。分期计息、支付完成后实时获取流水、联网模型和跨设备同步仍在后续范围。

GRDB 按序执行五份迁移，支持旧账本原地升级。当前文件版本为 5，包含 30 张业务表和 6 个视图，迁移记录由 GRDB 单独管理。界面测试使用虚构数据和隔离的临时库。

[导入与样例](imports.md) · [数据库设计与关系图](database.md) · [工程结构与验证命令](swift.md)
