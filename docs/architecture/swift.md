# folio · Swift 工程结构

[设计入口](README.md) · [数据库设计](database.md) · [XcodeGen 配置](../../project.yml)

继续使用一个 SwiftUI App、一个单元测试目标和一个 UI 测试目标。Swift 6 语言模式，最低 iOS 18。先按职责分目录，日常开发只需打开 `folio.xcodeproj` 的 `folio` scheme。根目录的 `project.yml` 是工程配置来源。

## 已落地的目录

```text
folio/
├── project.yml
├── folio.xcodeproj/
├── docs/architecture/
│   ├── README.md
│   ├── database.md
│   └── swift.md
├── folio/
│   ├── App/
│   │   ├── LedgerSession.swift
│   │   └── FolioApp.swift
│   ├── Domain/
│   │   ├── Ledger/
│   │   │   ├── AccountKind.swift
│   │   │   ├── CreditCycle.swift
│   │   │   ├── CreditModels.swift
│   │   │   ├── LedgerModels.swift
│   │   │   └── Yuan.swift
│   │   └── Planning/
│   │       ├── CashPlan.swift
│   │       ├── PlanningModels.swift
│   │       ├── PlanningWindow.swift
│   │       └── SpendingPlan.swift
│   ├── Infrastructure/
│   │   └── Persistence/
│   │       ├── AccountSettings.swift
│   │       ├── BillCommands.swift
│   │       ├── BillSchedule.swift
│   │       ├── CreditAccounts.swift
│   │       ├── CreditQueries.swift
│   │       ├── CreditRepayments.swift
│   │       ├── CreditStatements.swift
│   │       ├── LedgerStore.swift
│   │       ├── LedgerCommands.swift
│   │       ├── LedgerQueries.swift
│   │       ├── PlanningQueries.swift
│   │       ├── PlanningSettingsStore.swift
│   │       └── Migrations/
│   │           ├── 001_initial.sql
│   │           └── 002_planning.sql
│   ├── Features/
│   │   ├── Home/
│   │   │   ├── BalanceCard.swift
│   │   │   └── ContentView.swift
│   │   ├── Planning/
│   │   │   ├── BillEditor.swift
│   │   │   ├── PlanView.swift
│   │   │   ├── PlanningEditor.swift
│   │   │   └── PurchaseTrial.swift
│   │   └── Ledger/
│   │       ├── AccountEditor.swift
│   │       ├── CreditAccountView.swift
│   │       ├── CreditStatementView.swift
│   │       ├── HistoryView.swift
│   │       ├── LedgerEditors.swift
│   │       ├── LedgerLabels.swift
│   │       └── StatementEditor.swift
│   └── Assets.xcassets/
├── folioTests/
│   ├── FolioTests.swift
│   ├── Planning/
│   │   ├── CashPlanTests.swift
│   │   ├── PlanningWindowTests.swift
│   │   └── SpendingPlanTests.swift
│   └── Persistence/
│       ├── TestDatabase.swift
│       ├── LedgerMigrationTests.swift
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
    └── FolioUITests.swift
```

`docs` 通过 [XcodeGen 的 fileGroups](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#project) 显示在导航栏，不随 App 打包。建表脚本随 App 打包，测试从资源包读取同一份文件。

## 本地记账流程

用一笔虚构的支付宝消费验证从开账到撤销的全过程。

| 操作 | 可用现金 | 今日支出 | 核对内容 |
| --- | ---: | ---: | --- |
| 添加招商银行卡，期初余额填 10000 | ¥10,000.00 | ¥0.00 | 期初余额不计收入 |
| 点「+」，记录瑞幸咖啡 16.80 元，选餐饮、支付宝 | ¥9,983.20 | ¥16.80 | 银行卡扣一次，支付宝只记渠道 |
| 终止并重启应用，进入账单详情 | ¥9,983.20 | ¥16.80 | 账户、渠道、分类和备注都保留 |
| 确认撤销再重启 | ¥10,000.00 | ¥0.00 | 原单显示已撤销，无法二次撤销 |

1. [LedgerSession](../../folio/App/LedgerSession.swift) 在启动时打开文件，回到前台或日期变化时刷新。同一账本的读写交给 [LedgerStore](../../folio/Infrastructure/Persistence/LedgerStore.swift) 管理。
2. [录入页](../../folio/Features/Ledger/LedgerEditors.swift) 用 [Yuan](../../folio/Domain/Ledger/Yuan.swift) 将输入精确转换为分，区分实际扣款账户和支付渠道。开账可填零，收支与转账必须为正数。转账双方须为不同账户。
3. [写入命令](../../folio/Infrastructure/Persistence/LedgerCommands.swift) 在一次写事务内核对请求、账户和开账日，写入操作、凭证、分录和分类，再过账。失败时回滚，撤销时追加反向凭证。
4. [快照查询](../../folio/Infrastructure/Persistence/LedgerQueries.swift) 在一次读取中返回账户、现金、今日支出和账单。保存成功后重新查询，读取失败时只能重读，避免重新记账。首页显示今天最近四笔，可以查看当天全部账单、按账户筛选，或在完整账单中搜索。

## 信用账户实测流程

1. 添加招商银行卡，填写期初余额 ¥10,000。点「添加花呗或信用卡」，选择花呗，信用额度填 ¥2,000。核对账单日、还款日和默认还款账户。已有欠款可填入「期初欠款」，它将作为一条未出账项目。若要补录一份过去的账单，请把开账日设置在该期出账日或之前。
2. 在花呗详情点「记消费」，输入便利店 ¥68.40。也可从首页「+」选择账户。此时现金仍是 ¥10,000，今日支出 ¥68.40，未出账为 ¥68.40。
3. 拿到实际账单后，点「确认出账」。按实际日期和明细核对，可填写实际金额比对。留空时使用所选项目的合计。确认后，本期应还 ¥68.40，现金和消费保持原值。
4. 从这期账单进入「记录还款」。测试中先登记 ¥20，重启后现金 ¥9,980，剩余应还 ¥48.40。再选择「填入全部应还」，确认后现金 ¥9,931.60，信用欠款为零。今日支出仍是 ¥68.40。
5. 记错还款时，在还款记录点开详情并撤销。出账选错时，在从未记录过还款的最新账单里点「撤回本次出账」，重新选择明细。退款、利息、费用和分期暂未开放录入。

[设置修改](../../folio/Infrastructure/Persistence/AccountSettings.swift)只改变名称、额度、账期和默认付款账户。已有账单沿用确认的日期。收支、还款和冲销的具体记账约定见[信用账户过账](database.md#花呗和信用卡的本地过账)。

## 资金计划实测流程

1. 新建一张工资卡，期初余额填 ¥10,000。点首页金额上方的「未来 30 天可支配」，进入「资金计划 → 设置」。选择每月固定，发薪日填 25 天后的日号，应急金填 ¥3,000，基本生活费按天填 ¥70。
2. 在「添加待付」中填写房租 ¥5,000，日期选今天，开启每月重复。回到首页核对三个金额。当前现金 ¥10,000，预计现金余量 ¥5,000，可支配 ¥2,000，25 天日均 ¥80。
3. 打开「试算一笔」，输入 ¥500。现金付款后预计可支配 ¥1,500，日均 ¥60，基本生活费差 ¥250。已添加花呗或信用卡时，可切换到对应账户查看预计还款日。本期要还且指定了还款卡时会检查该卡余额。关闭后没有新增消费。
4. 实际交租后点首页最近待付或计划内的房租明细登记。现金减至 ¥5,000，今日支出增加 ¥5,000，可支配仍是 ¥2,000。也可从首页「+」录入支出，核对后勾选同额待付。候选项不会自动选中。若已经记过房租，直接关联已有支出即可。记错时在账单详情撤销，或仅解除关联。
5. 单次发薪日、应急金、基本生活费、后续信用预留和跳过当期待付的计算规则见[周期和固定支出](database.md#周期和固定支出)。试算只用当前快照。新增或修改计划不会发起支付。

## 新功能放在哪里

| 目录 | 负责什么 | 首个落地场景 |
| --- | --- | --- |
| `App/` | 组合依赖、启动恢复、根导航 | 启动时打开本地库，失败时保护原始文件 |
| `Domain/Ledger/` | 账户与记账规则，保持纯 Swift | [AccountKind](../../folio/Domain/Ledger/AccountKind.swift) 定义账户性质和可否纳入现金 |
| `Domain/Planning/` | 资金规划和纯计算 | [SpendingPlan](../../folio/Domain/Planning/SpendingPlan.swift) 接收已核对快照，返回未还本金、本期应还、额外预留和两个首页金额 |
| `Application/` · 按需创建 | 一次用户意图对应一个用例，负责权限、事务范围、读写顺序和重试 | `RecordTransaction`、`SettleDebt`、`BuildHomeSnapshot` |
| `Infrastructure/Persistence/` | 迁移、数据库连接、参数绑定、查询及快照映射 | 从过账视图读取业务输入，精确处理缺失、冲销和错误 |
| `Infrastructure/Import/` · 按需创建 | 外部账单解析、来源标识和字段标准化 | 支付宝、微信、云闪付、银行各用一个解析器，输出统一候选事件 |
| `Features/` | SwiftUI 页面、交互状态和展示格式 | `Home` 显示可支配金额和今天的账单，`Ledger` 负责记账和撤销，`Planning` 负责周期、待付、预留和试算 |
| `folioTests/` 与 `folioUITests/` | 分开验证领域规则、实际数据库约束和用户操作 | 新增功能时补同名场景测试，优先写一笔正常操作、一笔失败回滚和一次重试 |

只为已有实现创建目录。资金规划计算和账本模型不依赖 SwiftUI、SQLite 或网络。页面只触发业务动作和展示结果，不能自行拼接 SQL 或再算一次余额。工程通过 Swift Package Manager 固定 [GRDB 7.12.1](https://github.com/groue/GRDB.swift/releases/tag/v7.12.1)。同一份账本共用一个 DatabaseQueue，连接创建时启用外键和递归触发器。现有 `TestDatabase` 只用于测试，在内存库执行固定样例，不能作为用户输入的写入接口。

## 后续如何接入分期和来源核对

普通消费本金的手动还款已经接入。后续加入外部通知、分期和心愿预留时，按下面的顺序扩展。

1. **录入**　用户手动确认，或解析器提交一条可追溯的扣款事件。来源记录只提供证据。
2. **应用用例**　在本地确认权限与操作 ID，找出已有交易，核对真正扣款账户和待核销期次。只有扣款通知、缺原账单时转入待核对。
3. **领域规则**　将本金、利息和费用分别分配到未结清期次。计算本次应消耗的显式预留，避免重复占用。
4. **持久化**　在同一事务写操作、交易草稿和分录，过账后附来源及预留变更。出错整体回滚。所有来自用户和外部来源的值使用绑定参数。
5. **首页读取**　在同一快照读取可用现金、非债务待付、剩余期次和预留。检查本金覆盖、来源缺口、扣款账户和无日期应付，再调用 `SpendingPlan.project()`。界面展示结果和可追溯明细。
6. **撤销**　对关联期次做精确冲销，恢复已使用的预留和可恢复的关联。不能删除原始凭证。

后续接入来源匹配、账单批次与异常确认，复用现有的过账和撤销约束。开放 Agent 操作前先实现权限和额度校验。

## 在工程根目录验证

只检查空库时运行下面的命令，预期依次为版本 `2`、完整性 `ok`，外键检查没有返回行。

```sh
sqlite3 -bail :memory: "PRAGMA foreign_keys=ON; PRAGMA recursive_triggers=ON; BEGIN IMMEDIATE;" ".read folio/Infrastructure/Persistence/Migrations/001_initial.sql" ".read folio/Infrastructure/Persistence/Migrations/002_planning.sql" "COMMIT; PRAGMA user_version; PRAGMA integrity_check; PRAGMA foreign_key_check;"
```

调整文件目录或 `project.yml` 后重新生成工程。只改已有 Swift 内容可直接使用 Xcode 构建。

```sh
xcodegen generate
```

在 Xcode 选择本机已有的 iPhone 模拟器，运行 Product → Test。以下命令使用本次验证的型号，若其他机器没有该型号，改用已安装的模拟器。

```sh
xcodebuild -project folio.xcodeproj -scheme folio -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO test
```

| 想复核的结果 | 测试文件 |
| --- | --- |
| 固定与滚动周期、可支配金额、信用试算与缺口 | [周期](../../folioTests/Planning/PlanningWindowTests.swift) · [试算](../../folioTests/Planning/CashPlanTests.swift) |
| 付款前后金额、重复待付、关联与撤销、重试和预留 | [PlanningFlowTests.swift](../../folioTests/Persistence/PlanningFlowTests.swift) |
| 初次建库、旧版迁移、再次打开、拒绝不兼容或损坏的账本 | [LedgerMigrationTests.swift](../../folioTests/Persistence/LedgerMigrationTests.swift) |
| 输入金额、精度和边界 | [AmountTests.swift](../../folioTests/Persistence/AmountTests.swift) |
| 磁盘持久化、并发重试、失败回滚、转账与撤销 | [LocalLedgerTests.swift](../../folioTests/Persistence/LocalLedgerTests.swift) |
| 花呗与信用卡的额度、短月、跨年、选账、部分还款和撤销 | [开户](../../folioTests/Persistence/CreditAccountTests.swift) · [日期](../../folioTests/Persistence/CreditCycleTests.swift) · [对账](../../folioTests/Persistence/CreditLedgerTests.swift) |
| 开账、消费、重启、隐私遮罩、撤销、收入、转账、信用账单与还款 | [FolioUITests.swift](../../folioUITests/FolioUITests.swift) |
| 预留策略、已攒金额、生活费保护、溢出与缺失 | [SpendingPlanTests.swift](../../folioTests/Planning/SpendingPlanTests.swift) |
| 储值、钱包、冻结、未知余额 | [AccountTests.swift](../../folioTests/Persistence/AccountTests.swift) |
| 借贷平衡、禁止篡改、冲销及失败重试 | [JournalTests.swift](../../folioTests/Persistence/JournalTests.swift) |
| 跨开账日、暂挂清分、退款和二级分类 | [CorrectionsTests.swift](../../folioTests/Persistence/CorrectionsTests.swift) |
| 跨期还款、提前结清、费用减免与预留恢复 | [DebtTests.swift](../../folioTests/Persistence/DebtTests.swift) |
| 亲友借入借出、消费贷款、部分收还 | [LoanTests.swift](../../folioTests/Persistence/LoanTests.swift) |
| 多来源去重、授权、撤销和预留上限 | [ImportAndReserveTests.swift](../../folioTests/Persistence/ImportAndReserveTests.swift) |

测试不访问真实支付账户。Debug 构建的 UI 测试用 `FOLIO_TEST_LEDGER` 传入随机 UUID 选择独立临时库，同一用例重启时复用该文件。Release 构建没有此入口。首次构建需要 Xcode 解析已锁定的 GRDB 依赖。模拟器使用合成账本验证升级。真机锁屏、实际历史账本和外部导入还需单独验证。
