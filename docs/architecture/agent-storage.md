# Agent 数据库与后续草案

[产品范围](agent.md) · [调用与恢复](agent-tools.md) · [原生边界与验收](agent-swift.md)

## 现行账本 v8 与设备库 v2

[第五阶段](agent-habits.md)沿用两套现行结构。批量分类里的逐笔菜单选择随同一笔确认写入分类意图，使用现有变更日志的 chosen_category_id 字段，关联回执和目标分类。直接勾选、批量接受建议和旧版回执没有这个标志。撤销后取当前分录指向的操作重新核验。账本内不增加习惯表。

[第六阶段](agent-finance.md)没有新增账本表或设备任务表。提醒、时间线、心愿试算和模型结果只保留在内存。财务提醒类型的额外许可随原服务记录留在本机钥匙串，旧记录缺少该字段时按未授权处理。恢复备份后需要重新绑定和授权。

设备工作区另有 [ClassificationPreferences](../../folio/Infrastructure/Agent/HabitPreferences.swift) 文件，使用完整文件保护并排除在系统备份之外。它保存开关、绑定和偏好版本，以及仅在忽略时使用的来源摘要和操作顺序。商户名、分类、金额和个人资料不写入该文件。后台和锁定时清空内存中的建议，换库后不继承学习开关。

选择「下次手动分类后提醒」时，保存本次统计所见的账本最新操作序号。只有同来源的有效手选序号大于它时才重新提示。撤销退款、旧账到达记录日期或其他来源发生新操作都不算新的手选。操作顺序只在当前设备和账本绑定内比较。

[第七份账本迁移](../../folio/Infrastructure/Persistence/Migrations/007_agent_receipts.sql)在 v6 上增加 `agent_receipts`。每一行对应一个用户确认的分类、关联或退款请求。组 ID、组内次序、数量、摘要及来源证据与账本事实一起提交。`v_agent_receipt_provenance` 和 `v_agent_receipt_audit` 用于核验实际操作、分录、来源和操作日志。撤销追加新操作和日志，原回执保留。账本备份包含这些记录，恢复时[验证](../../folio/Infrastructure/Backup/BackupValidation.swift)它们之间的关系。

[第八份迁移](../../folio/Infrastructure/Persistence/Migrations/008_agent_rules.sql)增加 `source_events.identified_merchant`，旧来源默认不具备商户证明。`grants` 保存单笔和每月限额，`agent_rule_versions` 固定实际付款账户、平台、导入范围、完整商户、目标分类、设备绑定及有效期。修订时停用旧授权，在同一规则下追加版本。`agent_rule_receipts` 将每次新支出的分类结果与来源、分录、授权、执行月和金额绑定。撤销追加操作，不删除原回执。恢复备份后只保留历史，设备绑定更新，必须重新授权。

[写入器](../../folio/Infrastructure/Persistence/RuleImport.swift)只在原始导入事务中应用分类。`v_agent_rule_lineage`、`v_agent_rule_provenance` 和 `v_agent_rule_audit` 分别校验授权版本、交易来源与变更日志。月累计按同一 `rule_id` 的所有版本计算，包括已停用和已撤销的操作。详见[自动分类流程](agent-rules.md)。

[AgentWorkspace](../../folio/Infrastructure/Agent/AgentWorkspace.swift) 在账本旁建立有文件保护的 `ledger.sqlite.agent/`，排除系统备份。`Binding` 保存本机绑定和首次打开时已有的批次 ID。按需创建 `tasks.sqlite`。只读演示使用内存任务库。练习账本拥有独立临时目录。导出和恢复的内容不包含设备库。

[AgentTaskStore](../../folio/Infrastructure/Agent/AgentTaskStore.swift) 依次注册设备迁移 `agent_001_reviews` 和 `agent_002_pending_steps`，设置 `user_version=2`。下表是当前结构。

| 表 | 存放内容 | 约束 |
| --- | --- | --- |
| `agent_tasks` | 绑定、批次、摘要、总数、状态、代次、持有进程和租约 | 同一绑定、同一批次只有一项任务。运行时续租 60 秒 |
| `agent_findings` | 已完成顺序、来源事件 ID、原因码与可选目标交易 ID | 同一任务的序号和事件分别唯一。只允许关联或退款保存目标 |
| `agent_events` | 领取、暂停、失败、取消、完成的代次和时间 | 与相应状态在同一事务写入 |
| `agent_steps` | 等待核实的请求和组编号、绑定、任务、摘要、顺序、总数与撤销标志 | 无金额、模型响应或确认票。重启只核实结果，无法从这里发起写入 |

每页一起提交，进度来自已落库的连续结果。过期或被接管的请求不能再写。恢复时按当前证据重新计算建议，任何错配使该批次重新开始。锁屏和进入后台会中断运行，进程重启后可重新领取。恢复账本前作废原绑定，旧记录即使仍在设备库里，也不能作为新账本的结果。任务表不保存商户、账户名、金额、账单原文或模型对话。

## 第三阶段的本机配置

[ModelKeychain](../../folio/Infrastructure/Agent/ModelKeychain.swift)在同一个受保护目录另存 `ModelDevice` 随机定位符。绑定和定位符彼此独立。恢复备份时更换 `Binding`，原许可无法匹配新账本。设备上的服务及月计数继续使用原定位符。

[ModelVault](../../folio/Infrastructure/Agent/ModelVault.swift)把配置版本、配置与密钥、绑定到一个服务的字段许可、北京时间月份和用量整体存入一项不参与同步的钥匙串记录。移除服务会同时移除对应密钥和许可，保留本机累计次数。预览、响应与临时编号仅驻留内存。此阶段没有新增 SQLite 迁移，未创建下文的路由、计费或记忆表。详见[模型与隐私](agent-providers.md)。

## 后续目标结构

下面两套 DDL 仅用于在内存中记录早期设计和后续服务。第一段以[前六份迁移](../../folio/Infrastructure/Persistence/Migrations)为起点，第二段以空库为起点。草案中的回执和设备表与现行表有同名对象。请勿在实际账本或设备库上执行。后续功能应分别从账本 v8 和设备 v2 增量升级。

## 数据归属

| 存放处 | 内容 | 生命周期 |
| --- | --- | --- |
| 账本 | 现有 `grants`、`operations`、`change_log` 以及新增的 `agent_rule_versions`、`agent_receipts` | 保留随账本迁移的事实和审计。恢复后规则仅供回看 |
| 独立设备库 | 会话、卡片引用、任务、建议、可删除记忆、模型配置引用、发送许可、费用与预占 | 本机文件保护，排除在账本导出及系统迁移之外。关闭 Agent 仍可使用账本 |
| 设备私有凭据存储 | 密钥、服务地址及设备绑定。表里只保存随机引用或公开的代号 | 不随备份迁移。密钥失效、配置更换、绑定缺失时停止对应能力 |
| 内存 | 单次确认凭证、模型可见的临时别名映射、当前会话代次、已投影内容 | 锁定、切换账本、手动取消或超时就失效。重启后不能恢复确认权 |

时间戳为 UTC 秒。金额为 CNY 整分。业务日沿用原业务日，授权月按规则固定时区的**执行日**计算，不能由账单日期或模型指定。请求与账本 ID 由本机生成。所有摘要为 32 字节，输入格式见[工具协议](agent-tools.md#一次确认和一次提交)。设备表中跨库的字符串 ID 只用于定位，重新读账本才能采信。

## 账本追加两张表

一个分类规则版本绑定一条现有 `grants`。同一实际账户、来源、来源范围和精确商户只对应一条规则谱系。改分类、改限额、续期或重新启用均撤销旧授权、追加新版本，不能借换版本重置当月累计。没有“所有账户”通配符。有效期是 `[granted_at, expires_at)`。

```sql
CREATE TABLE agent_rule_versions (
    grant_id TEXT PRIMARY KEY REFERENCES grants(id),
    rule_id TEXT NOT NULL CHECK (length(rule_id)>0),
    revision INTEGER NOT NULL CHECK (revision>0),
    binding TEXT NOT NULL CHECK (length(binding)>0),
    account_id TEXT NOT NULL REFERENCES accounts(id),
    provider TEXT NOT NULL CHECK (provider IN ('alipay','wechat','unionPay','bank')),
    scope TEXT NOT NULL CHECK (length(scope)>0),
    merchant TEXT NOT NULL CHECK (length(trim(merchant))>0),
    category_id TEXT NOT NULL REFERENCES categories(id),
    zone TEXT NOT NULL CHECK (length(zone)>0),
    expires_at INTEGER NOT NULL,
    UNIQUE (rule_id, revision),
    UNIQUE (account_id, provider, scope, merchant, revision)
) STRICT;

CREATE TRIGGER agent_rule_guard BEFORE INSERT ON agent_rule_versions
BEGIN
    SELECT RAISE(ABORT,'invalid classification grant') WHERE NOT EXISTS (
        SELECT 1 FROM grants g JOIN categories c ON c.id=NEW.category_id
        WHERE g.id=NEW.grant_id AND g.action='classify' AND g.revoked_at IS NULL
          AND g.account_id=NEW.account_id AND g.granted_at<NEW.expires_at
          AND g.max_per_action_minor>0 AND g.max_per_cycle_minor>=g.max_per_action_minor
          AND c.kind='expense' AND c.archived_at IS NULL
          AND (c.parent_id IS NULL OR EXISTS (
              SELECT 1 FROM categories parent WHERE parent.id=c.parent_id AND parent.archived_at IS NULL))
    );
    SELECT RAISE(ABORT,'invalid rule succession') WHERE NEW.revision>1 AND NOT EXISTS (
        SELECT 1 FROM agent_rule_versions r JOIN grants g ON g.id=r.grant_id
        WHERE r.rule_id=NEW.rule_id AND r.revision=NEW.revision-1
          AND g.revoked_at IS NOT NULL AND r.account_id=NEW.account_id
          AND g.revoked_at<=(SELECT granted_at FROM grants WHERE id=NEW.grant_id)
          AND r.provider=NEW.provider AND r.scope=NEW.scope
          AND r.merchant=NEW.merchant AND r.zone=NEW.zone
    );
END;

CREATE TABLE agent_receipts (
    request_id TEXT PRIMARY KEY REFERENCES operations(id),
    task_id TEXT NOT NULL CHECK (length(task_id)>0),
    digest BLOB NOT NULL CHECK (length(digest)=32),
    kind TEXT NOT NULL CHECK (kind IN ('classify','link','refund')),
    transaction_id TEXT NOT NULL REFERENCES transactions(id),
    source_id TEXT REFERENCES source_events(id),
    posting_id TEXT REFERENCES postings(id),
    category_id TEXT REFERENCES categories(id),
    refund_id TEXT UNIQUE REFERENCES transactions(id),
    grant_id TEXT REFERENCES agent_rule_versions(grant_id),
    cycle_start TEXT,
    amount_minor INTEGER NOT NULL CHECK (amount_minor>0),
    CHECK (kind<>'classify' OR grant_id IS NOT NULL OR source_id IS NULL),
    CHECK ((grant_id IS NULL AND cycle_start IS NULL) OR
           (grant_id IS NOT NULL AND kind='classify' AND source_id IS NOT NULL
            AND cycle_start IS NOT NULL AND date(cycle_start,'start of month') IS cycle_start)),
    CHECK ((kind='classify' AND posting_id IS NOT NULL AND category_id IS NOT NULL
            AND refund_id IS NULL) OR
           (kind IN ('link','refund') AND posting_id IS NULL AND category_id IS NULL
            AND source_id IS NOT NULL AND (kind='refund')=(refund_id IS NOT NULL)))
) STRICT;
CREATE INDEX agent_by_task ON agent_receipts(task_id);
CREATE INDEX agent_quota ON agent_receipts(grant_id, cycle_start);
CREATE UNIQUE INDEX agent_auto_once ON agent_receipts(posting_id) WHERE grant_id IS NOT NULL;
CREATE UNIQUE INDEX agent_auto_source ON agent_receipts(source_id) WHERE grant_id IS NOT NULL;

CREATE TRIGGER agent_receipt_guard BEFORE INSERT ON agent_receipts
BEGIN
    SELECT RAISE(ABORT,'invalid operation') WHERE NOT EXISTS (
        SELECT 1 FROM operations o WHERE o.id=NEW.request_id
          AND o.action=CASE NEW.kind WHEN 'classify' THEN 'classify' ELSE 'match' END
          AND o.actor=CASE WHEN NEW.grant_id IS NULL THEN 'user' ELSE 'agent' END
          AND o.grant_id IS NEW.grant_id
    );
    SELECT RAISE(ABORT,'invalid annotation') WHERE NEW.kind='classify' AND NOT EXISTS (
        SELECT 1 FROM postings p JOIN posting_details d ON d.posting_id=p.id
        JOIN transactions t ON t.id=p.transaction_id JOIN accounts a ON a.id=p.account_id
        JOIN categories c ON c.id=d.category_id
        WHERE p.id=NEW.posting_id AND p.transaction_id=NEW.transaction_id
          AND t.status='posted' AND t.kind='expense' AND a.kind='expense'
          AND p.amount_minor=NEW.amount_minor AND d.operation_id=NEW.request_id
          AND d.category_id=NEW.category_id AND c.kind='expense' AND c.archived_at IS NULL
          AND d.manually_locked=(NEW.grant_id IS NULL)
          AND EXISTS (SELECT 1 FROM change_log log WHERE log.operation_id=NEW.request_id
                      AND log.entity='posting_details' AND log.entity_id=NEW.posting_id
                      AND log.field='category_id' AND log.new_value=NEW.category_id
                      AND (NEW.grant_id IS NULL OR log.old_value IS NULL))
          AND (c.parent_id IS NULL OR EXISTS (
              SELECT 1 FROM categories parent WHERE parent.id=c.parent_id AND parent.archived_at IS NULL))
          AND NOT EXISTS (SELECT 1 FROM transactions x
              WHERE x.kind='reversal' AND x.status='posted' AND x.related_id=t.id)
    );
    SELECT RAISE(ABORT,'invalid evidence link') WHERE NEW.kind<>'classify' AND NOT EXISTS (
        SELECT 1 FROM source_links l JOIN source_events s ON s.id=l.event_id
        JOIN transactions t ON t.id=l.transaction_id
        WHERE l.event_id=NEW.source_id AND l.unlinked_by IS NULL AND s.state='accepted'
          AND s.amount_minor=NEW.amount_minor AND t.status='posted'
          AND EXISTS (SELECT 1 FROM change_log d WHERE d.operation_id=NEW.request_id
                      AND d.entity='source_events' AND d.entity_id=NEW.source_id
                      AND d.field='decision' AND d.new_value IS NOT NULL)
          AND NOT EXISTS (SELECT 1 FROM transactions x
              WHERE x.kind='reversal' AND x.status='posted' AND x.related_id=t.id)
          AND ((NEW.kind='link' AND t.id=NEW.transaction_id AND l.operation_id=NEW.request_id
                AND l.created_entry=0 AND t.kind='expense' AND EXISTS (
                    SELECT 1 FROM postings p JOIN accounts a ON a.id=p.account_id
                    WHERE p.transaction_id=t.id AND p.amount_minor=NEW.amount_minor AND a.kind='expense'))
            OR (NEW.kind='refund' AND t.id=NEW.refund_id AND t.kind='refund'
                AND t.related_id=NEW.transaction_id AND t.operation_id=l.operation_id AND l.created_entry=1
                AND s.event_type='refund' AND EXISTS (
                    SELECT 1 FROM postings p JOIN accounts a ON a.id=p.account_id
                    JOIN postings original ON original.account_id=p.account_id
                    WHERE p.transaction_id=t.id AND p.amount_minor=NEW.amount_minor
                      AND a.is_spendable=1 AND a.archived_at IS NULL AND a.known_from IS NOT NULL
                      AND original.transaction_id=NEW.transaction_id AND original.amount_minor<0)
                AND EXISTS (SELECT 1 FROM operations o WHERE o.id=l.operation_id
                            AND o.actor='user' AND o.action='record' AND o.grant_id IS NULL)))
    );
    SELECT RAISE(ABORT,'rule scope or quota') WHERE NEW.grant_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM agent_rule_versions r JOIN grants g ON g.id=r.grant_id
        JOIN operations o ON o.id=NEW.request_id JOIN source_events s ON s.id=NEW.source_id
        JOIN source_links l ON l.event_id=s.id AND l.transaction_id=NEW.transaction_id
        WHERE r.grant_id=NEW.grant_id AND g.revoked_at IS NULL
          AND o.created_at>=g.granted_at AND o.created_at<r.expires_at
          AND r.category_id=NEW.category_id AND r.provider=s.provider AND r.scope=s.source_scope
          AND r.merchant=s.merchant_hint AND s.state='accepted' AND l.unlinked_by IS NULL
          AND l.created_entry=1 AND l.import_id=s.import_id AND s.revision_of IS NULL
          AND s.review_reason IS NULL AND EXISTS (
              SELECT 1 FROM transactions origin WHERE origin.id=NEW.transaction_id
                AND origin.occurred_at=s.occurred_at AND origin.operation_id=l.operation_id)
          AND s.event_type IN ('payment','debit') AND s.direction='out' AND s.date_only=0
          AND s.external_id IS NOT NULL AND s.occurred_at>g.granted_at AND s.occurred_at<=o.created_at
          AND EXISTS (SELECT 1 FROM import_batches b JOIN operations i ON i.id=b.operation_id
                      WHERE b.id=s.import_id AND b.undone_by IS NULL
                        AND i.created_at>g.granted_at AND i.created_at<=o.created_at)
          AND s.account_id=r.account_id AND s.amount_minor=NEW.amount_minor
          AND EXISTS (SELECT 1 FROM postings p WHERE p.transaction_id=NEW.transaction_id
                      AND p.account_id=r.account_id AND p.amount_minor=-NEW.amount_minor)
          AND EXISTS (SELECT 1 FROM accounts a WHERE a.id=r.account_id AND a.archived_at IS NULL
                      AND (a.is_spendable=1 OR a.kind IN ('credit_card','pay_later')))
          AND NEW.amount_minor<=g.max_per_action_minor
          AND NEW.amount_minor<=g.max_per_cycle_minor-(
              SELECT coalesce(sum(h.amount_minor),0) FROM agent_receipts h
              JOIN agent_rule_versions v ON v.grant_id=h.grant_id
              WHERE v.rule_id=r.rule_id AND h.cycle_start=NEW.cycle_start)
    );
END;

CREATE TRIGGER agent_rule_no_update BEFORE UPDATE ON agent_rule_versions
BEGIN SELECT RAISE(ABORT,'revoke and reissue'); END;
CREATE TRIGGER agent_rule_no_delete BEFORE DELETE ON agent_rule_versions
BEGIN SELECT RAISE(ABORT,'retain rule history'); END;
CREATE TRIGGER agent_receipt_no_update BEFORE UPDATE ON agent_receipts
BEGIN SELECT RAISE(ABORT,'immutable receipt'); END;
CREATE TRIGGER agent_receipt_no_delete BEFORE DELETE ON agent_receipts
BEGIN SELECT RAISE(ABORT,'retain receipt'); END;
```

**应用仍要验证的条件**。只有受信任的本机执行器能打开写事务。先读原值并验证未撤销、非历史、原业务类型和账户有效、分类与父级有效、手动锁、来源归属、授权绑定、生效时间、当前周期和剩余额度。SQL 触发器在写回执时做第二道检查，无法替代写入前对旧值和本机确认的检查。触发器报错必须抛出并回滚整个事务。禁止忽略失败或用替换写入吞掉冲突。

`transaction_id` 指被分类的消费、被关联的现有交易或被退款的原消费。`request_id` 始终等于根操作 ID。真实退款另有 `refund_id` 指向新退款流水，关联的 `record` 操作通过它查询。`amount_minor` 为本次归类的票面额、关联额或退款额。自动归类的限额只约束操作覆盖的票面总额，不是支出预算。人工分类的 `source_id` 为空，自动分类必须有直接创建来源。只有自动回执具有 `grant_id`，已撤销的回执仍计入当月总量。按分录和原始来源分别防重，即使撤销分类再撤销导入、更换分录 ID 后重导也不会自动重做。需人工重新处理。

## 设备库

本机独立的十张表按用途分组。`binding` 是当前账本在本设备上的随机代号。`sealed` 字段存放本机受保护的版本化数据，不存可执行脚本、确认票、模型密钥或整个账本。解析失败即停用相关记录。`binding`、版本和行 ID 参与内容校验。设备库生命周期独立，删除会话不删除业务回执和已发生的用量。

```sql
CREATE TABLE agent_threads (
    id TEXT PRIMARY KEY, binding TEXT NOT NULL,
    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    CHECK (updated_at>=created_at)
) STRICT;
CREATE INDEX agent_thread_time ON agent_threads(binding,updated_at);

CREATE TABLE agent_messages (
    thread_id TEXT NOT NULL REFERENCES agent_threads(id) ON DELETE CASCADE,
    seq INTEGER NOT NULL CHECK (seq>=0),
    role TEXT NOT NULL CHECK (role IN ('user','assistant','card')),
    sealed BLOB NOT NULL, created_at INTEGER NOT NULL,
    PRIMARY KEY (thread_id,seq)
) STRICT;

CREATE TABLE agent_tasks (
    id TEXT PRIMARY KEY, binding TEXT NOT NULL,
    thread_id TEXT REFERENCES agent_threads(id) ON DELETE SET NULL,
    kind TEXT NOT NULL CHECK (kind IN ('review','explain','simulate','rule')),
    event_key TEXT NOT NULL, state TEXT NOT NULL CHECK (state IN
      ('queued','running','waiting','paused','succeeded','failed','cancelled')),
    reason TEXT, checkpoint BLOB, revision INTEGER NOT NULL DEFAULT 0 CHECK (revision>=0),
    lease_until INTEGER, next_run INTEGER, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
    UNIQUE (binding,kind,event_key),
    CHECK ((state='running')=(lease_until IS NOT NULL)),
    CHECK (updated_at>=created_at)
) STRICT;
CREATE INDEX agent_due ON agent_tasks(binding,state,next_run);

CREATE TRIGGER agent_task_thread BEFORE INSERT ON agent_tasks
WHEN NEW.thread_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM agent_threads WHERE id=NEW.thread_id AND binding=NEW.binding)
BEGIN SELECT RAISE(ABORT,'wrong ledger thread'); END;
CREATE TRIGGER agent_task_guard BEFORE UPDATE ON agent_tasks
WHEN NEW.binding<>OLD.binding OR NEW.id<>OLD.id OR NEW.kind<>OLD.kind OR NEW.event_key<>OLD.event_key
  OR (OLD.state IN ('succeeded','cancelled') AND NEW.state<>OLD.state)
  OR (NEW.thread_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM agent_threads WHERE id=NEW.thread_id AND binding=NEW.binding))
BEGIN SELECT RAISE(ABORT,'invalid task identity or state'); END;
CREATE TRIGGER agent_thread_binding BEFORE UPDATE OF id,binding ON agent_threads
WHEN NEW.binding<>OLD.binding OR NEW.id<>OLD.id
BEGIN SELECT RAISE(ABORT,'immutable thread identity'); END;
CREATE TRIGGER agent_keep_event_key BEFORE DELETE ON agent_tasks
BEGIN SELECT RAISE(ABORT,'retain deduplication key'); END;

CREATE TABLE agent_steps (
    request_id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES agent_tasks(id),
    group_id TEXT NOT NULL, ordinal INTEGER NOT NULL CHECK (ordinal>=0),
    kind TEXT NOT NULL CHECK (kind IN ('classify','link','refund','rule_draft')),
    digest BLOB NOT NULL CHECK (length(digest)=32),
    sealed BLOB, expires_at INTEGER NOT NULL,
    state TEXT NOT NULL CHECK (state IN
      ('proposed','prepared','committed','rejected','stale','cancelled')),
    UNIQUE (task_id,group_id,ordinal),
    CHECK (sealed IS NOT NULL OR state IN ('committed','rejected','stale','cancelled'))
) STRICT;

CREATE TABLE agent_memories (
    id TEXT PRIMARY KEY, binding TEXT NOT NULL,
    topic BLOB NOT NULL CHECK (length(topic)=32),
    sensitivity TEXT NOT NULL CHECK (sensitivity IN ('habit','sensitive')),
    state TEXT NOT NULL CHECK (state IN ('learned','confirmed','blocked')),
    sealed BLOB, updated_at INTEGER NOT NULL, expires_at INTEGER,
    UNIQUE (binding,topic),
    CHECK (state<>'learned' OR (sensitivity='habit' AND expires_at IS NOT NULL)),
    CHECK ((state='blocked')=(sealed IS NULL))
) STRICT;

CREATE TABLE agent_profiles (
    id TEXT PRIMARY KEY,
    backend TEXT NOT NULL CHECK (backend IN ('device','custom','hosted')),
    config_ref TEXT NOT NULL UNIQUE, disabled_at INTEGER
) STRICT;

CREATE TRIGGER agent_profile_guard BEFORE UPDATE ON agent_profiles
WHEN NEW.id<>OLD.id OR NEW.backend<>OLD.backend OR NEW.config_ref<>OLD.config_ref
  OR OLD.disabled_at IS NOT NULL OR NEW.disabled_at IS NULL
BEGIN SELECT RAISE(ABORT,'replace profile with new identity'); END;

CREATE TABLE agent_routes (
    binding TEXT NOT NULL,
    purpose TEXT NOT NULL CHECK (purpose IN ('review','explain','simulate','rule')),
    priority INTEGER NOT NULL CHECK (priority BETWEEN 0 AND 3),
    profile_id TEXT NOT NULL REFERENCES agent_profiles(id),
    fields INTEGER NOT NULL CHECK (fields BETWEEN 0 AND 63),
    policy_revision INTEGER NOT NULL CHECK (policy_revision>0),
    approved_at INTEGER NOT NULL, expires_at INTEGER NOT NULL CHECK (expires_at>approved_at),
    PRIMARY KEY (binding,purpose,priority),
    UNIQUE (binding,purpose,profile_id)
) STRICT;

CREATE TABLE agent_budget (
    id INTEGER PRIMARY KEY CHECK (id=1), zone TEXT NOT NULL,
    token_limit INTEGER NOT NULL CHECK (token_limit>=0),
    currency TEXT, micro_limit INTEGER CHECK (micro_limit>=0),
    CHECK ((currency IS NULL)=(micro_limit IS NULL)),
    CHECK (currency IS NULL OR currency IN ('CNY','USD'))
) STRICT;

CREATE TABLE agent_attempts (
    id TEXT PRIMARY KEY, task_id TEXT NOT NULL REFERENCES agent_tasks(id),
    exchange_id TEXT NOT NULL, attempt_no INTEGER NOT NULL CHECK (attempt_no IN (1,2)),
    policy_revision INTEGER NOT NULL CHECK (policy_revision>0),
    profile_id TEXT NOT NULL REFERENCES agent_profiles(id),
    cycle_start TEXT NOT NULL CHECK (date(cycle_start,'start of month') IS cycle_start),
    status TEXT NOT NULL CHECK (status IN ('held','sent','unknown','settled','released')),
    reserved_tokens INTEGER NOT NULL CHECK (reserved_tokens>0),
    reserved_micro INTEGER CHECK (reserved_micro>=0),
    currency TEXT CHECK (currency IN ('CNY','USD')), quote_ref TEXT,
    input_tokens INTEGER CHECK (input_tokens>=0), output_tokens INTEGER CHECK (output_tokens>=0),
    actual_micro INTEGER CHECK (actual_micro>=0), created_at INTEGER NOT NULL,
    UNIQUE (exchange_id,attempt_no),
    CHECK (status='settled' OR (input_tokens IS NULL AND output_tokens IS NULL)),
    CHECK (input_tokens IS NULL OR input_tokens<=9223372036854775807-output_tokens),
    CHECK ((reserved_micro IS NULL)=(currency IS NULL)),
    CHECK (currency IS NULL OR quote_ref IS NOT NULL),
    CHECK (status<>'settled' OR (input_tokens IS NOT NULL AND output_tokens IS NOT NULL
           AND (currency IS NULL OR actual_micro IS NOT NULL))),
    CHECK (actual_micro IS NULL OR (currency IS NOT NULL AND status='settled'))
) STRICT;
CREATE INDEX agent_usage ON agent_attempts(cycle_start,status);

CREATE TRIGGER agent_hold_guard BEFORE INSERT ON agent_attempts
WHEN NEW.status<>'held' OR NEW.input_tokens IS NOT NULL OR NEW.output_tokens IS NOT NULL
  OR NOT EXISTS (
    SELECT 1 FROM agent_tasks t JOIN agent_routes r ON r.binding=t.binding AND r.purpose=t.kind
    JOIN agent_profiles p ON p.id=r.profile_id
    WHERE t.id=NEW.task_id AND t.state='running' AND t.lease_until>NEW.created_at
      AND r.profile_id=NEW.profile_id AND r.policy_revision=NEW.policy_revision
      AND r.approved_at<=NEW.created_at AND NEW.created_at<r.expires_at
      AND (r.fields & 1)=1 AND p.disabled_at IS NULL AND p.backend='custom')
  OR NOT EXISTS (
    SELECT 1 FROM agent_budget b WHERE b.id=1
      AND NEW.reserved_tokens<=b.token_limit-(
        SELECT coalesce(sum(CASE WHEN status='settled' THEN input_tokens+output_tokens
                                 ELSE reserved_tokens END),0)
        FROM agent_attempts WHERE cycle_start=NEW.cycle_start AND status<>'released')
      AND (b.micro_limit IS NULL OR (
        NEW.currency=b.currency AND NEW.reserved_micro IS NOT NULL
        AND NOT EXISTS (SELECT 1 FROM agent_attempts
          WHERE cycle_start=NEW.cycle_start AND status<>'released' AND currency IS NOT b.currency)
        AND NEW.reserved_micro<=b.micro_limit-(
          SELECT coalesce(sum(CASE WHEN status='settled' THEN actual_micro ELSE reserved_micro END),0)
          FROM agent_attempts WHERE cycle_start=NEW.cycle_start AND status<>'released'))))
  OR (NEW.attempt_no=2 AND NOT EXISTS (
    SELECT 1 FROM agent_attempts WHERE exchange_id=NEW.exchange_id AND attempt_no=1
      AND task_id=NEW.task_id AND status='released'))
BEGIN SELECT RAISE(ABORT,'invalid send reservation'); END;

CREATE TRIGGER agent_attempt_guard BEFORE UPDATE ON agent_attempts
WHEN NEW.id<>OLD.id OR NEW.task_id<>OLD.task_id OR NEW.exchange_id<>OLD.exchange_id
  OR NEW.attempt_no<>OLD.attempt_no OR NEW.policy_revision<>OLD.policy_revision
  OR NEW.profile_id<>OLD.profile_id OR NEW.created_at<>OLD.created_at
  OR NEW.cycle_start<>OLD.cycle_start OR NEW.reserved_tokens<>OLD.reserved_tokens
  OR NEW.reserved_micro IS NOT OLD.reserved_micro OR NEW.currency IS NOT OLD.currency
  OR NEW.quote_ref IS NOT OLD.quote_ref OR NOT (
      (OLD.status='held' AND NEW.status IN ('sent','released')) OR
      (OLD.status='sent' AND NEW.status IN ('unknown','settled')) OR
      (OLD.status='unknown' AND NEW.status='settled'))
BEGIN SELECT RAISE(ABORT,'invalid accounting transition'); END;
CREATE TRIGGER agent_attempt_keep BEFORE DELETE ON agent_attempts
BEGIN SELECT RAISE(ABORT,'retain usage'); END;

CREATE TABLE agent_events (
    seq INTEGER PRIMARY KEY,
    task_id TEXT NOT NULL REFERENCES agent_tasks(id) ON DELETE CASCADE,
    code TEXT NOT NULL CHECK (code IN
      ('queued','started','waiting','paused','denied','stale','applied','recovered',
       'cancelled','failed','succeeded','budget','unknown')),
    created_at INTEGER NOT NULL
) STRICT;
```

### 设备数据如何更新

- `threads/messages` 保存用户可见消息和卡片类型、证据引用、取数时点。聊天历史可关闭。卡片再次打开先校验绑定和权限再查账，已失效的证据不能靠旧文本复活。删除会话时清除正文和派生摘要，并解除任务关联。仍在运行的任务只依赖独立的最小参数，若需已删除正文则暂停。
- `tasks/steps/events` 保留检查点、进度和有限原因码。导入键取「已提交批次 ID + 用途」，周期补查用「业务日 + 用途」，App 升级不改变键。手动重跑使用新意图 ID。检查点包含游标、总数、完成数和引用，明文不得含账单原文。候选卡片在本地临时保留，重启按引用重算。披露过的字段及范围指纹也属于受保护的检查点，不能写入日志。用户选定条目后才创建步骤。终态按保留期清除消息关联、检查点、步骤载荷和事件，留下不含正文的任务去重键与终态，防止前台扫描重启已取消批次。用量和财务回执独立保留。
- `memories` 以设备密钥生成的主题摘要去重。普通习惯可选择学习，例如三笔不同的人工确认记录一致才记住，默认 90 天后过期。只采纳有明确用户选择记录且未撤销的样本。手工锁和用户身份本身都不足以证明用户实际选择过该分类。导入推断、规则结果、模型猜测不作为人工证据。受保护内容含类型、值、证据引用及确认时间。涉及收入、借贷、疾病、家庭和重大目标或无法判定敏感性，未经单独确认不写记忆，可在当前会话临时处理。用户可随时编辑、删除、禁学。禁学只留不可逆主题代号，允许解除。删除或证据撤回时同时清理派生摘要、检索缓存和待用上下文，过期响应作废。独立的有效规则在界面另列，提供同时停用选项。
- `profiles/routes` 的一条配置引用固定目的地、模型和密钥版本。凭据存储按版本只写一次，配置替换需新引用和重新同意。任何路由变化都会提升该用途的策略版本并清空在途的旧授权，撤销后再启用也不重用旧版本。删除或撤销路由及时作废旧任务的发送许可，保留历史用量所需代号。候补顺序不能扩大可见范围。`fields` 从低位起为任务引用与计数、粗粒度时间、匿名商户组、金额区间、精确汇总、经预览的提问片段，映射和拒绝条件见[外发权限](agent-tools.md#外发权限和模型路由)。未勾选字段不发。任何位均不准发送订单号、账号、原文件、凭据或完整历史。
- `budget/attempts` 在设备维度按固定时区的自然月汇总，所有远程配置共用。缺少预算行时禁止远程调用。设备库触发器在预占时校验已记用量和上限。账户授权、当前月份、真实时钟、报价和发送前复查由应用负责。更换账本和服务商不重置。计价与用量策略见[费用预占](agent-tools.md#费用预占)。每个逻辑模型往返保存同一个 `exchange_id`，第 2 次预占仅能跟随同任务已释放的第 1 次，重启不清零。月中改时区或计价币种下月生效，本月不得借改配置清零。报价快照在本地按 `quote_ref` 保存，不依赖服务商当前报价。

## 升级、备份与恢复

1. 实施时沿用 [LedgerStore](../../folio/Infrastructure/Persistence/LedgerStore.swift) 的迁移清单和必需对象检查。旧版数据不自动产生规则、回执或额度。两个库分别迁移。设备库故障应禁用 Agent，保留手工记账。
2. [当前备份](../../folio/Infrastructure/Backup/LedgerBackup.swift)复制整本账。规则作用域、商户、分类、授权与回执会随加密备份导出，导出页要明确说明。设备库和私有凭据不参与。恢复前由 [BackupValidation](../../folio/Infrastructure/Backup/BackupValidation.swift) 对照同版迁移精确检查结构，并重验外键、规则谱系、历史有效期、原操作和回执、退款归属及累计上限。重放原操作与历史记录，使用原 `source_links` 的事件、交易、归属标志和批次，以及原资金分录。撤销再导入时 [ImportCommands](../../folio/Infrastructure/Persistence/ImportCommands.swift) 可更新同一来源的批次和账户，不能拿今天的 `source_events.import_id/account_id`、已变的分类或已撤销的授权否定历史成功回执。
3. 正式替换、损坏恢复或撤回恢复前，先停止新请求、等待在途写完成、持久作废设备绑定和待确认票，再允许替换。写入失活标记失败则停止替换。替换后分配新代号，旧规则留作历史，启用须新建授权版本，发送目的地重新选择。失败或崩溃重开时保持停用，绝不根据账本里自带的代号恢复执行。只预览备份不切换绑定。
4. 同一设备日常锁定只换本次会话代次，正常重开可以对账续跑。换库后即使碰到同名账户、相同请求 ID 或一模一样的旧备份，也不能重放旧待办。找不到私有绑定时按新设备处理。
