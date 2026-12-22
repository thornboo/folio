# Agent 的 Swift 模块和验收

[范围](agent.md) · [两套表](agent-storage.md) · [工具协议](agent-tools.md) · [现有工程](swift.md)

沿用 SwiftUI 和 Swift 6。工程包括主应用、分享扩展、单元测试和界面测试四个目标。

## 已落地的第一阶段

- [AgentSession](../../folio/App/Agent/AgentSession.swift) 接收当前快照和设备工作区，串行切换前台任务。导入后只补查新批次，用户主动打开页面时纳入历史。Debug 专用的 [AgentDemo](../../folio/Infrastructure/Agent/AgentDemo.swift) 读取包内的虚构样例，使用临时账本和独立内存任务库。
- [AgentCoordinator](../../folio/App/Agent/AgentCoordinator.swift) 按页交给[本机工具选择器](../../folio/Domain/Agent/AgentModel.swift)选择已注册的只读调用，检查编号，使用[当前快照](../../folio/Domain/Agent/AgentReadTools.swift)核算结果。[证据摘要](../../folio/Infrastructure/Agent/AgentReviewKey.swift)和[设备任务库](../../folio/Infrastructure/Agent/AgentTaskStore.swift)负责进度复用与恢复。
- [整理页](../../folio/Features/Agent/AgentReviewView.swift)展示[核对依据](../../folio/Features/Agent/AgentFindingRow.swift)和[收支试算](../../folio/Features/Agent/AgentSpendingCard.swift)。只有用户在个人账本选择待办才进入原生核对页。示例没有任何保存到个人账本的路径。

## 已落地的第二阶段

- [候选和差异](../../folio/Domain/Agent/AgentActionBook.swift)从当前快照计算分类、关联、退款及撤销资格。[预览](../../folio/Domain/Agent/AgentDecision.swift)按[确定性摘要](../../folio/Domain/Agent/AgentDigest.swift)约束改动、顺序和有效期。
- [提议](../../folio/App/Agent/AgentProposals.swift)使用本机规则选出的一次性调用。[本机确认](../../folio/App/Agent/AgentDecisionSession.swift)持有临时权限。确认页与选择页共用[同一导航栈](../../folio/Features/Agent/AgentActionSheet.swift)。进入后台时撤销挂起的确认。
- [写入](../../folio/Infrastructure/Persistence/AgentWrites.swift)在同一 GRDB 事务复核事实、调用[分类命令](../../folio/Infrastructure/Persistence/AgentClassification.swift)或原生导入与冲销命令，保存[回执](../../folio/Infrastructure/Persistence/AgentReceipts.swift)。[界面测试](../../folioUITests/AgentActionUITests.swift)覆盖[练习步骤](agent-actions.md)和独立账本。

下方完整接口草图保留长期设计。当前实现以现有代码、[迁移](agent-storage.md)与各阶段验收为准。

## 已落地的第三阶段

[ModelSession](../../folio/App/Agent/ModelSession.swift)把手动联网和自动核对分开。它从限定的[输入结构](../../folio/Domain/Agent/ModelPrompt.swift)生成一次性预览，[ModelVault](../../folio/Infrastructure/Agent/ModelVault.swift)通过[钥匙串](../../folio/Infrastructure/Agent/ModelKeychain.swift)取对应密钥，交给[四种协议](../../folio/Infrastructure/Agent/ModelCodec.swift)和[临时 HTTPS 会话](../../folio/Infrastructure/Agent/ModelTransport.swift)。[使用说明](agent-providers.md)列出按次授权、月次数上限和异常处理。

## 已落地的第四阶段

[本机规则](agent-rules.md)由 [RuleEditor](../../folio/Features/Agent/RuleEditor.swift) 填写范围并发起试算，[RuleConfirmation](../../folio/Features/Agent/RuleConfirmation.swift) 单独确认。[RuleSession](../../folio/App/Agent/RuleSession.swift) 把预览绑定到当前会话与账本。[RuleRegistry](../../folio/Infrastructure/Persistence/RuleRegistry.swift) 读取授权和用量，[RuleImport](../../folio/Infrastructure/Persistence/RuleImport.swift) 在原导入事务中复核并执行。模型接口没有创建、启用或执行规则的入口。

## 已落地的第五阶段

- [AgentFocus](../../folio/App/Agent/AgentFocus.swift) 在发出摘要前将临时编号与本次报告中的原流水或支出集合对应。返回结果只能打开本窗口选中的项目。[分组核对与消费明细](../../folio/Features/Agent/AgentFocusView.swift)和原生确认页共用账本、快照和确认检查。
- [CategoryChoice](../../folio/Infrastructure/Persistence/CategoryChoices.swift) 核对当前分类的操作与来源。[RuleSuggestion](../../folio/Domain/Agent/RuleSuggestion.swift) 按精确商户范围筛选证据，最近三笔只用于展示，判断冲突时考虑整个 90 天窗口。[HabitSession](../../folio/App/Agent/HabitSession.swift) 在前台按账本版本重算，[本机偏好](../../folio/Infrastructure/Agent/HabitPreferences.swift) 与设备绑定一起失效。
- [建议卡和学习开关](../../folio/Features/Agent/HabitViews.swift) 沿用规则编辑器。启用前复查学习许可，提交事务内再读取有效证据。可运行[建议定位测试](../../folioTests/Agent/AgentFocusTests.swift)和[习惯测试](../../folioTests/Agent/RuleSuggestionTests.swift)。

## 已落地的第六阶段

- [财务分析](../../folio/App/Agent/FinancialAnalysis.swift)独立于文件导入，绑定快照、业务日和单笔上限。退出前台或隐藏金额后清空，晚到的结果无法替换新的分析。
- [现金预测](../../folio/Domain/Planning/CashForecast.swift)、[小额对比](../../folio/Domain/Agent/SmallSpendingAnalysis.swift)和[心愿影响](../../folio/Domain/Wishlist/WishImpact.swift)只读同一份账本。具体日期口径、试算示例和独立授权见[第六阶段说明](agent-finance.md)。

## 已落地的第七阶段 7A

- [问答入口](../../folio/Features/Agent/LedgerQuestionView.swift)持有独立的[只读会话](../../folio/App/Agent/QuestionSession.swift)。[日期解析](../../folio/Domain/Agent/QuestionPeriod.swift)和[问题解析](../../folio/Domain/Agent/QuestionParser.swift)保留明确条件，分别交给[流水汇总](../../folio/Domain/Agent/QuestionLedger.swift)和[计划查询](../../folio/Domain/Agent/QuestionPlan.swift)。
- [问答说明](agent-questions.md)列出支持的问法和验证路径。原句只存在于当前页面，用户可单独授权外部服务识别关键词。当前会话没有持久化表或后台任务。

## 第七阶段 7A.5 和 7B

- [图片记账](agent-receipts.md)由 [ReceiptSession](../../folio/App/Agent/ReceiptSession.swift) 管理本批图片与授权，[ReceiptImport](../../folio/Infrastructure/Persistence/ReceiptImport.swift) 复用原有凭证去重、账本写入和撤销流程。
- [个性化资金方案](agent-planning.md)将本机问句转换成 [FundingIntent](../../folio/Domain/Planning/FundingPlan.swift)。[FundingBasis](../../folio/Domain/Planning/FundingBasis.swift) 汇总可支配、到期款、单卡余量和消费习惯。[FundingOffer](../../folio/Domain/Planning/FundingOffer.swift) 在原有储蓄与心愿写事务中校验单项确认。

## 后续完整方案的文件职责

| 建议位置 | 负责 | 不能做 |
| --- | --- | --- |
| `Domain/Agent/AgentTool.swift` | 封闭的请求、结果、错误和展示引用 | 访问 GRDB 或服务商 SDK |
| `Domain/Agent/AgentPolicy.swift` | 已授权字段的交集、规则条件、限额和记忆分级 | 拿模型输出当身份、凭据或金额依据 |
| `App/Agent/AgentCoordinator.swift` | 管理任务、租约、恢复、工具调用轮次、超时和取消 | 在网络请求期间持有账本事务 |
| `App/Agent/AgentAuthorization.swift` | 校验原生确认，匹配本机规则，管理会话与失效顺序 | 对模型公开发证能力 |
| `Infrastructure/Agent/AgentDeviceStore.swift` | 独立设备库、进度、对话与用量，凭据只存引用 | 改账或判断财务操作已完成 |
| `Infrastructure/Agent/AgentRouter.swift` | 投影、路由、预算与适配器。先接假模型，再接用户自配服务 | 拥有账本句柄、直接取得原始数据 |
| `Infrastructure/Persistence/AgentQueries.swift` | 从同一快照读取允许的事实和候选 | 重写余额、导入去重或储蓄算法 |
| `Infrastructure/Persistence/AgentCommands.swift` | 在原队列内核验、提交和查回执，按业务补偿 | 接收模型原始 JSON 或任意 SQL |
| `Features/Agent/` | 对话、图表、待核对卡片、规则预览、历史与模型设置 | 直接决定是否越过确认 |

**依赖方向**。SwiftUI 通过 [LedgerSession](../../folio/App/LedgerSession.swift) 与协调器交互。协调器面向领域类型和窄接口。读工具只拿受限查询接口，模型适配器只拿脱敏后的字节。只有授权入口能交给账本执行器一个经过核验的动作。单 target 依靠访问控制、注入边界和测试维持隔离，不能把 Swift 目录当作沙箱。

## 接口草图

以下独立类型用来校对职责和并发边界。省略具体编码、数据库实现和服务商请求。`ToolIntent` 是严格解析完成后的内部表达，没有公开写入命令。只把白名单内容编码成 `ProjectedInput`，原始响应要在访问工具之前经过严格解析。

```swift
import Foundation

enum AgentPurpose: String, Sendable { case review, explain, simulate, rule }
enum Resolution: String, Sendable { case link, refund }
struct Alias: Hashable, Sendable { let raw: String }
struct CategoryHint: Sendable {
    let posting: Alias
    let category: Alias
}

enum ToolIntent: Sendable {
    case reviewSummary(batch: Alias)
    case reviewCandidates(event: Alias)
    case smallSpending
    case available
    case simulate(scenario: Alias)
    case merchantGroup(members: [Alias])
    case proposeCategories(items: [CategoryHint])
    case proposeReview(event: Alias, transaction: Alias, resolution: Resolution)
    case draftRule(example: Alias, category: Alias)
}

struct SessionScope: Sendable, Equatable {
    let binding: UUID
    let generation: UUID
}
struct TaskLease: Sendable {
    let taskID: UUID
    let version: Int64
    let purpose: AgentPurpose
    let scope: SessionScope
}
struct CallScope: Sendable {
    let lease: TaskLease
    let profileID: UUID
    let policyRevision: Int64
    let snapshotID: UUID
    let exchangeID: UUID
    let attemptID: UUID
}
enum ModelReply: Sendable {
    case request(ToolIntent)
    case showResult(calls: [Alias])
}
struct ProjectedInput: Sendable {
    let attemptID: UUID
    let bytes: Data
}
protocol ModelAdapter: Sendable {
    func respond(to input: ProjectedInput) async throws -> Data
}
protocol ToolParser: Sendable {
    func parse(_ data: Data, for scope: CallScope) throws -> ModelReply
}

enum CardKind: Sendable { case group, classify, link, refund, ruleDraft }
enum ToolOutput: Sendable {
    case facts(snapshotID: UUID, resultID: UUID)
    case proposal(cardID: UUID, kind: CardKind)
}
protocol AgentTools: Sendable {
    func evaluate(_ intent: ToolIntent, for scope: CallScope) async throws -> ToolOutput
}

enum LedgerEffect: Sendable {
    case classify(transaction: String, posting: String, category: String, source: String?)
    case link(event: String, transaction: String)
    case refund(event: String, original: String)
}
struct PendingEffect: Sendable {
    let requestID: UUID
    let expectedState: Data
    let effect: LedgerEffect
}
struct PreparedGroup: Sendable {
    let lease: TaskLease
    let groupID: UUID
    let digest: Data
    let items: [PendingEffect]
    let expiresAt: Date
}
struct AuthorizedGroup: Sendable {
    let prepared: PreparedGroup
    fileprivate let permitID: UUID
    fileprivate init(_ group: PreparedGroup, permitID: UUID) {
        prepared = group
        self.permitID = permitID
    }
}
struct LedgerReceipt: Sendable {
    let requestID: UUID
    let digest: Data
    let refundID: String?
    let undone: Bool
}
protocol AgentWriter: Sendable {
    func commit(_ group: AuthorizedGroup) async throws -> [LedgerReceipt]
    func receipts(for group: PreparedGroup) async throws -> [LedgerReceipt]
}
protocol AgentJobs: Sendable {
    func claim(taskID: UUID, in scope: SessionScope) async throws -> TaskLease
    func prepare(_ group: PreparedGroup) async throws
    func reconcile(_ group: PreparedGroup, receipts: [LedgerReceipt]) async throws
    func pause(_ lease: TaskLease, reason: PauseReason) async throws
}
enum PauseReason: Sendable { case locked, stale, budget, unknownUsage, needsReview }
```

- `fileprivate` 构造器和发证者放在同一授权文件。凭证保存在受信任的进程内登记表，绑定摘要、会话、任务租约、执行方式和时限。执行器向登记表核销后取得人工确认或具体授权版本。凭证不可编解码或缓存。单有一个 UUID 不能调用写入口。
- `AgentTools.evaluate` 可保存设备端建议，不持有 `AgentWriter`。`CallScope` 只在本机上下文登记表使用，每次解析、工具求值与展示之前都要与当前状态核对。`showResult` 只允许引用本轮成功结果，不能产生新的工具调用。查询结果用受会话限制的本机引用承载。渲染器取原始事实，投影器按每个目的地重新构造受限结果。`ModelAdapter` 不接收 `SessionScope`、`LedgerSnapshot`、内部 ID、确认票或账本对象。`attemptID` 仅用于适配器本机对账。
- `AgentJobs` 存草稿和检查点，不持久化确认票。`claim` 使用设备库版本比较并交换。协调器不得把一次 `await` 前读到的权限、任务或账本身份当成之后仍然有效的事实。租约被接管后，旧结果一律丢弃。
- 规则启用、撤销、分类纠正和解除关联是独立的原生用户用例，不属于 `ToolIntent`。授予后即便禁用所有模型，规则仍可在本机工作。关闭整个 Agent 会暂停规则及模型调用，不影响原生功能。

## 接入现有账本的顺序

1. [ImportPlanner](../../folio/Domain/Import/ImportPlanner.swift) 和 [ImportCommands](../../folio/Infrastructure/Persistence/ImportCommands.swift) 继续决定哪些记录已入账。只在导入提交后排任务。若入队前中断，前台按有效批次扫描补齐。旧账本首次启用只建立基线，历史整理由用户发起。规则仅消费其生效后的新记录。
2. [导入建议](../../folio/Domain/Import/ImportPlanner.swift)按类型和商户查找可复用的历史选择。按 `posting_details.operation_id → agent_receipts.request_id` 排除整理页的批量分类，也排除已归档及不能按一级名称复用的二级分类。保留本次显式选择、清空和原文件提示之间的区别。自动分类通过 `agent_rule_receipts` 排除，同样不能成为无条件的导入默认值或记忆证据。
3. [LedgerQueries](../../folio/Infrastructure/Persistence/LedgerQueries.swift)读取分类 ID、父分类、完整路径、锁和来源。[LedgerCommands](../../folio/Infrastructure/Persistence/LedgerCommands.swift)在整笔重新保存时保留相同分类的实际 ID，并保留用户手动清空的锁。[生活费](../../folio/Infrastructure/Persistence/PlanningQueries.swift)按父分类和退款后净额计算。
4. [账本内部分类命令](../../folio/Infrastructure/Persistence/AgentClassification.swift)按 ID 操作。限于已过账未冲销的支出对方分录。人工确认用 `user/classify` 并写手工锁。已授权的自动分类使用 `agent/classify` 和有效 `grant_id`，保留未锁定状态。现有 `LedgerCommand.start` 固定为用户身份，规则另有受限入口，不能给模型一个可传 `actor` 的参数。记录变更前后的分类、锁、详情行是否存在、原操作 ID 和项目，标签独立保留。
5. [ImportResolution](../../folio/Infrastructure/Persistence/ImportResolution.swift) 保留原生事务入口。内部用例接受调用者的 `db`，供原有界面与 Agent 确认共用。人工授权 `link` 仅关联已有普通支出，复核 [canMatch](../../folio/Domain/Import/EvidenceReview.swift) 并只加来源。`refund` 复核 `canRefund`、`potentialReturn` 和原现金账户，采用用户 `match` 决策加独立 `record` 退款，拒绝信用退款和可疑重复。回执在同一事务最后插入。保留原有摘要和过账触发器。
6. `LedgerSession.save` 继续协调前台写入，提交后刷新失败不能重写。所有会改变执行资格的本机动作与最终提交通过同一串行入口排序。执行前占用短暂的不可重入区间，确认任务租约、会话、绑定和授权仍有效，再在 `LedgerStore.queue.write` 内同步重查业务约束并写入。禁止在这个区间做模型调用。锁定优先清空 UI 和挂起请求，已进入不可中断的事务以账本回执为准。
7. [SmallSpending](../../folio/Domain/Ledger/SmallSpending.swift)、[CashPlan.simulate](../../folio/Domain/Planning/CashPlan.swift)、[SpendingPlan](../../folio/Domain/Planning/SpendingPlan.swift) 和 [SavingsBook](../../folio/Domain/Savings/SavingsBook.swift) 提供事实。额度、实际收入、预留转存、固定支出和可支配金额均由原领域计算。存在资金缺口、待核对事项或缺少必要输入时沿用原模块的不可建议状态。

## 撤销与依赖

**分类撤销**由用户发起新 `user/undo`，`undo_of` 指向原操作。事务内检查当前详情仍是那次结果，分类、项目、锁、来源、交易均未被后续修改且没有既有撤销。原先无详情行则删除本次新增的行，否则精确恢复旧值及原操作引用。原修改的 `change_log` 按字段保存 `category_id`、`manually_locked`、`operation_id`、`project_id` 及 `existed`，旧值为空和行不存在必须区分。变更记在新的 `change_log`。再次点击读取已有撤销。批量撤销先显示冲突，确认后对最终勾选项原子提交。

[撤销导入](../../folio/Infrastructure/Persistence/ImportUndo.swift) 会保留后来改过分类的流水。首版保持此保护。撤销导入前列出将保留的记录，提供「先撤销分类」入口。只有确实恢复原始详情后才可能随批次冲销。其他来源、储蓄、已出账、关联心愿、待付和退款等既有保护全部保留。

**关联纠正**使用原生 `unlinkImport`，只重开来源。**退款纠正**走原生流水冲销和来源重开，不能用解除关联代替资金冲销。历史页按 `undo_of`、`unlinked_by` 或退款的反向交易判断现状。无法安全撤销时显示阻塞依赖，不删除原操作。撤销分类不恢复额度，也不触发同笔自动重做。

## 分阶段验收

第一阶段可运行[工具](../../folioTests/Agent/AgentReadToolsTests.swift)、[协调器](../../folioTests/Agent/AgentCoordinatorTests.swift)、[设备库](../../folioTests/Agent/AgentTaskStoreTests.swift)、[会话](../../folioTests/Agent/AgentSessionTests.swift)和[界面测试](../../folioUITests/AgentUITests.swift)。第二阶段另有[确认与撤销](../../folioTests/Agent/AgentDecisionTests.swift)、[重试](../../folioTests/Agent/AgentReplayTests.swift)、[备份](../../folioTests/Agent/AgentDecisionBackupTests.swift)和[回执约束](../../folioTests/Agent/AgentReceiptSchemaTests.swift)测试。第三阶段新增下表的外部建议。第四阶段可复测[自动分类](agent-rules.md)。长期记忆和硬预算仍待实现。

| 阶段 | 必须通过的场景 | 失败时边界 |
| --- | --- | --- |
| 1 · 本地只读 | 用[虚构样例](../../folioTests/Import/ExampleStatementTests.swift)和假模型，从整理卡打开三项待核对，四份文件重复导入新增为 0。咖啡只算一次，分析前后现金 504000 分、净支出 6000 分。隐藏金额时聊天、卡片、通知、朗读及应用切换快照不泄露金额 | 无网络也能核对，分析前后账本业务表相同 |
| 2 · 人工确认 | 只关联证据不改余额。用户核对后记 850 分退款，余额 504850 分、净支出 5150 分、待办 2。重复确认、提交后杀进程、刷新失败均只出现一次。批量分类改一项后整个旧批失效。精确撤销后可正常撤销原导入 | 缺确认、信用退款、已退款、订单冲突、同价不同订单一律不自动合并或过账 |
| 3 · 外部建议 | [四种协议](../../folioTests/Agent/ModelIntegrationTests.swift)、[设备密钥](../../folioTests/Agent/ModelVaultTests.swift)、[跨窗口与恢复](../../folioTests/Agent/ModelSessionTests.swift)、[前后台与预览](../../folioUITests/ModelUITests.swift) | 默认零请求，撤权、掩码、后台和旧预览无法继续，模型不能写账 |
| 4 · 自动分类 | 单笔限额 3000 分，月累计 3000 分。先归类 1680 分，换版本后再归类 1320 分可行，1321 分不可行。撤权或超过额度后，同商户新导入的无分类记录仍为空。另测并发、跨月、撤销、旧回调、时钟回拨、手工锁、同名子类及同来源重导 | 授权失效产生 0 笔新改动，账户余额、储蓄和债务完全不变 |
| 5 · 习惯建议 | 手选证据达到门槛后出现分类草稿，取消预览不会生成规则 | 采纳模型建议不构成手选证据 |
| 6 · 财务分析 | 手记和导入都能预警，日期随周期更新。购买、退款、预留和信用还款口径与实际账本一致 | 未授权不外发，模型排序不改账，缺失余额或还款计划时不猜测 |
| 后续 · 私有记忆与完整计费 | 删除会话不丢已提交回执。敏感记忆缺确认不保存。用捕获请求的假服务验字段及目标切换，输入注入、超额、伪造确认、撤权和计费未知都不能额外发送。试算与原生数字一致 | 无配置走本地路径。日志仅含有限原因码、次数和耗时，禁止正文、密钥、账户和金额 |
| 每个可写阶段 | 旧版本升级、损坏或篡改文件、全库备份恢复及撤回、替换中断和设备库缺失。用已取消任务及相同 ID 的旧备份验证失活。复跑[现有工程回归](swift.md)以及[储蓄转存](savings.md) | 旧规则、旧请求和旧路由触发次数均为 0，历史回执可读，原有账本可独立使用 |

### 三个优先做故障注入的位置

- **模型返回前用户改了分类或锁机**。让旧回调晚到，检查没有写入、发送或新的解锁凭证，刷新后显示手工结果。
- **账本已提交，设备任务尚未更新**。在两次写之间强制终止，再次进入只能补齐状态。反向在插回执前抛错，验证原操作、分录、变更和额度全部回滚。
- **外部服务收到请求但未返回用量**。模拟超时和重启，预占保留、候补请求数为 0。把旧服务的授权撤回后重试，拦截任何旧上下文外发。
