# folio · 备份与恢复

[设计入口](README.md) · [本地账本](database.md#本地文件与手记) · [工程结构](swift.md)

## 换机前先试一次恢复预览

1. 打开「资产 → 设置 → 备份与恢复」。尚未添加账户时，点引导页右上角「从备份恢复」也可进入。选择「导出加密备份」，输入两次同一个独立密码，至少 8 个字符。请单独妥善保管密码，folio 无法找回它。
2. 点「选择保存位置」，在系统「文件」中保存。换机请使用新设备能访问的位置，例如 iCloud 云盘。仅存在原手机里的文件不能帮助找回丢失的手机。导出成功后会显示本机上次导出时间，后续记账需要重新导出。
3. 选「从备份文件恢复」，找到刚保存的 `.foliobackup` 文件，输入相同密码，点「校验并预览」。核对时间、账户数、交易数、储蓄目标和余额、心愿数、导入批次和金额。只想验证文件时点「取消」即可。
4. **恢复会整本替换。** 请先导出要保留的最新记录。确定要替换时，在预览里点「恢复这份备份 → 替换并恢复」。预览后若发生记账或锁屏，需重新校验。
5. 如果选错了文件，在「备份与恢复」的「本机恢复副本」中点「恢复前的账本」，使用刚才恢复时的密码。恢复这份副本也会替换整个账本，新记的交易不会合并。副本仅在本机保存，下一次恢复成功后轮换。确定不再需要时，点副本旁的垃圾桶，再点「删除副本」。删除后无法用它撤回恢复，当前账本不受影响。

账本打不开时，如界面提供「从备份恢复」，校验通过并确认后会启用一份独立的账本，损坏的文件仍保留在原处。若提示账本来自更高版本，请先升级应用。

## 备份内容

- 备份包含整份本地数据库，涵盖账户、已入账与已撤销的交易、分类、花呗和信用卡账单、还款、资金计划、[周期收入与待付](database.md#周期和固定支出)、到账关联和跳过记录、[储蓄](savings.md)、[心愿单](wishlist.md)、预留、导入证据和核对历史。储蓄目标、各卡存放金额、实际转账关联和撤销历史会一同恢复。心愿的备注、链接、冷静期、购买关联和转为还款预留的记录也会保留。交易数量与 App 账单列表口径一致，期初余额不算一笔消费。
- [项目、预算和订阅](database.md#预算周期与订阅跟踪)随账本保存，包括本期额度、已确认的调整、订阅提醒和停止记录。恢复时检查周期边界、用户操作和待付关联。未采纳的建议根据恢复后的账本重新计算。
- [拆分与回款](database.md#消费归属与回款)保留各份金额、回款关联、转自担记录和合并关系。已确认的商户别名、批量修正前后值和撤销历史随账本恢复。还原前核对金额、关联流水和操作记录，健康检查结果按恢复后的账本重新生成。
- 外观模式、隐藏金额、小额消费上限与上次导出时间是设备偏好。备份不增加原始对账文件、系统钥匙串、其他备份或导出密码。
- 文件导出由用户发起。应用不会定时上传或跨设备合并账本。系统备份设置仍由 iOS 管理。实时账本沿用设备文件保护，独立密码只用于备份。
- 当前数据库镜像上限为 128 MiB。设备要有足够空间存放临时快照、加密副本和 SQLite 的事务日志。

## 导出和恢复契约

[LedgerBackup](../../folio/Infrastructure/Backup/LedgerBackup.swift) 通过 [SQLite 在线备份接口](https://www.sqlite.org/backup.html) 从正在使用的 GRDB 队列复制一致的数据库，把临时副本整理为无外部日志依赖的独立镜像，检查并重开后封装。导入只读取有大小限制的普通文件。解密和迁移只在受保护的私有临时目录操作。结束时清理，意外退出留下的临时目录在下一次启动时清理。

[BackupCipher](../../folio/Infrastructure/Backup/BackupCipher.swift) 的文件格式 v1 和账本结构版本各自演进。密码按 NFC 规范化、保留空格，编码为 UTF-8，最多 1024 字节。PBKDF2-HMAC-SHA256 固定 600,000 次，派生 32 字节密钥。每份文件重新生成盐和随机数。使用 [CryptoKit AES-GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm) 并认证整个明文文件头。

| 顺序 | 长度 | 内容 |
| --- | --- | --- |
| 文件头 | 25 字节 | ASCII `FOLIOBAK`、版本字节 1、16 字节随机盐 |
| 随机数 | 12 字节 | 每次封装独立生成 |
| 密文 | 可变 | 明文为大端无符号 64 位 Unix 秒数，随后是完整 SQLite 文件 |
| 认证标签 | 16 字节 | 密码错误或内容变更均停止解密 |

[BackupValidation](../../folio/Infrastructure/Backup/BackupValidation.swift) 在只读、关闭受信任架构的连接上检查镜像长度、版本与实际迁移集合。根据内置迁移生成同版本参考库，核对表、索引、视图与触发器的定义，并单独识别早期 v2 的待付关联唯一索引。结构通过后再检查 SQLite 完整性、外键、分录平衡、冲销、导入归属、债务覆盖和预留边界。从版本 5 起检查心愿购买及解除关联的补偿流水。从版本 6 起校验储蓄存放账户、转账方向、有效分配合计和撤销关系。恢复时按确认顺序重新核算每个目标的余额，验证它们的合计与资金计划相同。旧版本的备份在暂存库内升级，源文件保持原样。过大的月度待付展开规模会被拦截。通过检查后才迁移暂存库并读取快照。

从账本 v20 起，备份包含[历史迁移记录](imports.md#迁移历史账单)。恢复预览的「导入记录」合计普通导入与历史迁移的批次数，已撤销的批次仍保留记录。[恢复校验](../../folio/Infrastructure/Persistence/LegacyQueries.swift)按原始凭证逐批核对类型、金额、新增与关联笔数、期初时点和各账户变动。遇到已撤销的批次，保留当时的校验结果，并检查该批次的来源已经解除关联。备份不含原始导出文件和图片。

[LedgerSession](../../folio/App/LedgerSession.swift) 将预览与原始密文、当前账本和本次会话绑定。正常恢复先生成加密的恢复副本，再以 SQLite 备份事务写入同一个活动队列。提交前失败会回滚，提交后才清理更早的副本。若进程恰好中断在轮换期间，可能留下多份可选的有效副本。恢复副本放在应用私有的 `Recovery` 目录并排除在系统备份外。

原库损坏时，[LedgerLocation](../../folio/Infrastructure/Backup/LedgerLocation.swift) 将恢复结果写到独立的 `Recovered/<UUID>/ledger.sqlite`，关闭并校验后才原子写入 `ActiveLedger` 标记。标记只能选择本应用创建的 UUID 目录。标记无效或目标丢失会停止打开，防止误建空库。

从账本 v7 起，[用户确认的账单操作](agent-actions.md)随账本备份。恢复前核对回执分组、来源、分类详情、退款凭证与原始变更日志。带有撤销标记的操作必须指向实际纠正的那张回执。原生界面直接纠正的交易无需额外标记。恢复后可在「账单整理 → 整理建议与操作记录 → 操作记录」查看历史，仍符合条件的改动可以撤销。本机进度和一次性确认不会进入备份。可运行[回执备份与撤回测试](../../folioTests/Agent/AgentDecisionBackupTests.swift)。

从账本 v8 起，备份还包含[自动分类规则](agent-rules.md)、使用额度的回执和撤销记录。恢复、撤回恢复或更换设备后，原设备绑定不能授权新操作。可逐条重新授权，同月已用额度仍计入上限。

## 验证入口

- [密码、异构样本和密文篡改](../../folioTests/Backup/BackupCipherTests.swift)
- [已还账单、导入去重、混合转存、回转取出、撤销与跨库恢复](../../folioTests/Backup/BackupLedgerRoundTripTests.swift)
- [带心愿预留、购买和撤销记录的加密备份](../../folioTests/Wishlist/WishPurchaseTests.swift)
- [历史版本、已认证的异常账本、写入中断和日志中的最新交易](../../folioTests/Backup/BackupSafetyTests.swift)
- [锁屏、过期预览、损坏原库和重启](../../folioTests/Backup/BackupSessionTests.swift)
- [导出、错误密码、对比金额、确认替换和撤回](../../folioUITests/BackupUITests.swift)

普通测试检查入口和密码确认。完整的「文件」往返测试需要一台全新的独立模拟器，启用编译条件 `FOLIO_FILES_TESTS` 后运行 `BackupUITests/testSystemFiles`。此用例会在模拟器的「我的 iPhone」写入一份虚构账本的加密文件，并从该位置读回。

在根目录把下面命令中的 `SIMULATOR_ID` 换成专用测试模拟器的标识符。去掉 `-only-testing` 参数可连同其他单元测试和界面测试一起运行。

```sh
xcodebuild -project folio.xcodeproj -scheme folio \
  -destination 'platform=iOS Simulator,id=SIMULATOR_ID' \
  -parallel-testing-enabled NO \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG FOLIO_FILES_TESTS' \
  -only-testing:folioUITests/BackupUITests/testSystemFiles test
```
