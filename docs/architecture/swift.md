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
│   │   └── FolioApp.swift
│   ├── Domain/
│   │   ├── Ledger/AccountKind.swift
│   │   └── Planning/SpendingPlan.swift
│   ├── Infrastructure/
│   │   └── Persistence/
│   │       ├── LedgerStore.swift
│   │       └── Migrations/001_initial.sql
│   ├── Features/
│   │   └── Home/ContentView.swift
│   └── Assets.xcassets/
├── folioTests/
│   ├── FolioTests.swift
│   ├── Planning/SpendingPlanTests.swift
│   └── Persistence/
│       ├── TestDatabase.swift
│       ├── LedgerMigrationTests.swift
│       ├── AccountTests.swift
│       ├── JournalTests.swift
│       ├── CorrectionsTests.swift
│       ├── DebtTests.swift
│       ├── LoanTests.swift
│       └── ImportAndReserveTests.swift
└── folioUITests/
    └── FolioUITests.swift
```

`App` 和 `Features/Home` 分别放原应用入口和原占位页面。它们的内容保持不变。`Assets.xcassets` 继续供 App 使用。`docs` 通过 [XcodeGen 的 fileGroups](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#project) 显示在导航栏，不随 App 打包。建表脚本随 App 打包，测试从资源包读取同一份文件。

## 新功能放在哪里

| 目录 | 负责什么 | 首个落地场景 |
| --- | --- | --- |
| `App/` | 组合依赖、启动恢复、根导航 | 启动时打开本地库，失败时保护原始文件 |
| `Domain/Ledger/` | 账户与记账规则，保持纯 Swift | [AccountKind](../../folio/Domain/Ledger/AccountKind.swift) 定义账户性质和可否纳入现金 |
| `Domain/Planning/` | 资金规划和纯计算 | [SpendingPlan](../../folio/Domain/Planning/SpendingPlan.swift) 接收已核对快照，返回未还本金、本期应还、额外预留和两个首页金额 |
| `Application/` · 按需创建 | 一次用户意图对应一个用例，负责权限、事务范围、读写顺序和重试 | `RecordTransaction`、`SettleDebt`、`BuildHomeSnapshot` |
| `Infrastructure/Persistence/` | 迁移、数据库连接、参数绑定、查询及快照映射 | 从过账视图读取业务输入，精确处理缺失、冲销和错误 |
| `Infrastructure/Import/` · 按需创建 | 外部账单解析、来源标识和字段标准化 | 支付宝、微信、云闪付、银行各用一个解析器，输出统一候选事件 |
| `Features/` | SwiftUI 页面、交互状态和展示格式 | `Home`、`Bills`、`Plan`、`Profile` 四个入口。心愿单归计划，账户与负债从我的和首页金额进入 |
| `folioTests/` 与 `folioUITests/` | 分开验证领域规则、实际数据库约束和用户操作 | 新增功能时补同名场景测试，优先写一笔正常操作、一笔失败回滚和一次重试 |

只为已有实现创建目录。资金规划计算和账本模型不依赖 SwiftUI、SQLite 或网络。页面只触发业务动作和展示结果，不能自行拼接 SQL 或再算一次余额。工程通过 Swift Package Manager 固定 [GRDB 7.12.1](https://github.com/groue/GRDB.swift/releases/tag/v7.12.1)。同一份账本共用一个 DatabaseQueue，连接创建时启用外键和递归触发器。现有 `TestDatabase` 只用于测试，在内存库执行固定样例，不能作为用户输入的写入接口。

## 一笔操作如何穿过工程

以一笔花呗还款为例，后续实现按下面的顺序接入。

1. **录入**　用户手动确认，或解析器提交一条可追溯的扣款事件。来源记录只提供证据。
2. **应用用例**　在本地确认权限与操作 ID，找出已有交易，核对真正扣款账户和待核销期次。只有扣款通知、缺原账单时转入待核对。
3. **领域规则**　将本金、利息和费用分别分配到未结清期次。计算本次应消耗的显式预留，避免重复占用。
4. **持久化**　在同一事务写操作、交易草稿和分录，过账后附来源及预留变更。出错整体回滚。所有来自用户和外部来源的值使用绑定参数。
5. **首页读取**　在同一快照读取可用现金、非债务待付、剩余期次和预留。检查本金覆盖、来源缺口、扣款账户和无日期应付，再调用 `SpendingPlan.project()`。界面展示结果和可追溯明细。
6. **撤销**　对关联期次做精确冲销，恢复已使用的预留和可恢复的关联。不能删除原始凭证。

运行时第一步先实现本地空库初始化、开账、手记一笔、重启后查询和撤销。随后接来源匹配、账单批次、异常确认，再开放有范围和额度的 Agent 操作。页面开发沿用已选的深浅色首页视觉方向。

## 在工程根目录验证

只检查空库时运行下面的命令，预期依次为版本 `1`、完整性 `ok`，外键检查没有返回行。

```sh
sqlite3 -bail :memory: "PRAGMA foreign_keys=ON; PRAGMA recursive_triggers=ON; BEGIN IMMEDIATE;" ".read folio/Infrastructure/Persistence/Migrations/001_initial.sql" "COMMIT; PRAGMA user_version; PRAGMA integrity_check; PRAGMA foreign_key_check;"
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
| 预留策略、已攒金额、生活费保护、溢出与缺失 | [SpendingPlanTests.swift](../../folioTests/Planning/SpendingPlanTests.swift) |
| 储值、钱包、冻结、未知余额 | [AccountTests.swift](../../folioTests/Persistence/AccountTests.swift) |
| 借贷平衡、禁止篡改、冲销及失败重试 | [JournalTests.swift](../../folioTests/Persistence/JournalTests.swift) |
| 跨开账日、暂挂清分、退款和二级分类 | [CorrectionsTests.swift](../../folioTests/Persistence/CorrectionsTests.swift) |
| 跨期还款、提前结清、费用减免与预留恢复 | [DebtTests.swift](../../folioTests/Persistence/DebtTests.swift) |
| 亲友借入借出、消费贷款、部分收还 | [LoanTests.swift](../../folioTests/Persistence/LoanTests.swift) |
| 多来源去重、授权、撤销和预留上限 | [ImportAndReserveTests.swift](../../folioTests/Persistence/ImportAndReserveTests.swift) |

这些测试没有访问真实支付账户。通过启动测试仅证明原页面能启动。持久化升级、重启后还原、历史数据导入和真实设备验证仍要随对应功能补齐。
