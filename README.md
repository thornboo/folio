# folio

A local-first iOS app for tracking everyday spending, reconciling bills, and planning how much you can spend before payday.

[Release scope and submission checks](docs/architecture/release.md) · [RC1 read-only import checklist](docs/architecture/acceptance.md) · [Privacy policy draft](folio/Resources/PrivacyPolicy.txt) · [Data use and disclosure notes](docs/architecture/privacy.md)

[iOS visual guidelines](docs/design/README.md) · [Design tokens](docs/design/tokens.json)

[Track installments, loans and repayments](docs/architecture/swift.md#分期与借贷) · [How repayment reserves work](docs/architecture/database.md#分期和首页双金额)

[Schedule income and bills](docs/architecture/swift.md#收入和现金流预测) · [Check cash gaps and repayment pressure over 30, 60 or 90 days](docs/architecture/agent-finance.md#未来现金流和还款压力)

[Track budgets and renewals](docs/architecture/swift.md#预算与订阅) · [Review suggested spending limits](docs/architecture/agent-planning.md#消费预算建议与本期调整)

[Split purchases and track reimbursements](docs/architecture/swift.md#拆分与回款) · [Correct past expenses, group merchants and check the ledger](docs/architecture/swift.md#整理历史账单)

[Move your iCost or Shark ledger to folio](docs/architecture/imports.md#迁移历史账单) · [Try two overlapping sample exports](docs/architecture/imports.md#用两份样例核对迁移结果)

[Check a 10,000-entry ledger, restore a backup and reconcile a sample month](docs/architecture/swift.md#大账本与月末验证)

[App lock and draft recovery](docs/architecture/swift.md#应用锁与中断恢复) · [iPhone acceptance checklist](docs/architecture/device-checklist.md)

Import [payment app exports and password-protected ZIPs](docs/architecture/imports.md#批量对账与补漏) on device. [Check coverage](docs/architecture/imports.md#可支配金额与核对进度) before relying on the spending forecast. See [iOS payment capture limits](docs/architecture/payment-capture.md).

[Share bills and automate expense tracking](docs/architecture/share-inbox.md) · [Reconcile statements](docs/architecture/imports.md#批量对账与补漏) · [Sync selected email statements](docs/architecture/imports.md#邮箱自动同步) · [Find bills in your inbox](docs/architecture/imports.md#从邮箱查找) · [Read local email files](docs/architecture/imports.md#邮件账单) · [Use Siri and Shortcuts](docs/architecture/shortcuts.md) · [Plan spending and savings](docs/architecture/agent-planning.md) · [Read receipts from photos](docs/architecture/agent-receipts.md) · [Ask folio about your ledger](docs/architecture/agent-questions.md) · [Architecture and testing](docs/architecture/README.md)
