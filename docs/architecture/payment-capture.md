# 8G.2 · 国内支付后自动记账的可行性

**iOS 27 值得先验证银行扣款通知，再验证支付 App 通知。** 用户可在「快捷指令」里一次设置指定来源的通知触发条件。只要所需信息确实出现在通知里，就有机会省去每笔操作。没有通知或字段不完整时，用[批量对账](imports.md#批量对账与补漏)补齐。目前没有查到支付宝、微信支付和云闪付向第三方记账 App 提供通用的个人付款成功回调。

## iOS 27 能做到哪一步

- **系统已提供触发条件。** [Apple 中文更新说明](https://support.apple.com/zh-cn/149045)列出 iOS 27 的通知和截屏保存自动化。[iOS 27 快捷指令手册](https://support.apple.com/guide/shortcuts/apdfbdbd7123/10.0/ios/27)说明可以按收到通知触发，具体动作仍可能需要用户授权。设置在系统快捷指令里完成，folio 不能自行订阅通知中心或回读历史通知。
- **字段取决于通知。** [少数派的设备实测](https://sspai.com/post/114536)展示了按标题、副标题和正文筛选，读取 App 名称、通知时间等变量，以及正文折叠、商户缺失等局限。[Moneko 的配置说明](https://www.moneko.io/help/automatically-track-transactions-from-iphone-notifications-moneko)也展示了用指定来源的通知生成消费记录的做法。这些资料可证明路线值得试验，无法证明某个国内支付版本一定提供足够字段。
- **folio 还需要单独的接收动作。** 目前[收件箱动作](../../folio/App/Shortcuts/FolioShortcuts.swift)接收图片和文件，需要本机验证、打开应用。现有语音动作只预填一笔草稿。8G.2 仅做研究，没有新增读取通知的权限，也没有创建个人自动化。

## 适合先验证的支付场景

| 场景 | 先查哪条证据 | 最容易出错的情况 |
| --- | --- | --- |
| 支付宝绑银行卡 | 先查银行 App 的扣款通知，平台通知用于补充商户 | 两边各来一条。银行只显示「支付宝」时，不能只凭同额就合并两笔消费。 |
| 云闪付绑银行卡 | 先查发卡行扣款，再比对云闪付明细 | 发卡行延迟、退款、同一商户连续付款。 |
| 花呗 | 查支付宝消费凭证与花呗账单 | 还款日银行卡扣款只是一笔还款，不能再记为新的消费。 |
| 微信支付 | 优先用平台导出和绑卡扣款，通知需严格筛选 | 同名联系人、群消息都可能含付款字样。微信余额支付也可能没有银行扣款。 |

**建议的最小试验**　先让用户选择一家银行。仅在本机用明确的成功扣款模板提取方向、金额、时间和账户线索，匹配前先排除验证码、营销、失败及撤销。只传入脱敏后的结构化候选，禁止保留整段通知、完整卡号或聊天消息。通知时间单列，避免冒充交易时间。锁屏时若受保护存储不可用，放弃这次采集，后续用对账补齐。

快捷指令传来的 App 名称和文本无法证明交易真实性。候选默认进入待核对列表，在正式账单到达后优先用可靠订单号核对。缺少可靠标识、来源冲突、同额多笔、转账、还款和退款都需明确确认。既有的截图、文件或邮箱授权不扩展到通知。未核对候选不影响余额，不发给外部模型。

## 支付平台提供的凭证

- **支付宝**　[支付宝的接口说明](https://aipay.alipay.com/article/3152)指出用户授权受开放接口范围限制，商户对账无法覆盖消费者在其他商户的支出。建议由用户导出个人账单后分享给 folio。
- **微信支付**　[财付通隐私政策](https://www.tenpay.com/v3/helpcenter/low/privacy.shtml)列出「我 → 服务 → 钱包 → 账单 → 常见问题 → 下载账单」。[商户账单接口](https://pay.wechatpay.cn/doc/v3/merchant/4013071218)用于商户对账。
- **云闪付**　[银联 2019 年的说明](https://cn.unionpay.com/upowhtml/cn/templates/newInfo-nosub/91e7d15b1f404125a6a30cd9c0633db5/20191206134815.html)确认用户可查银行卡交易。当前可导出范围和第三方授权仍待核实，先用发卡行流水补漏。

## iPhone 上哪些信号值得用

| 入口 | 系统能提供什么 | folio 的处理建议 |
| --- | --- | --- |
| 用户主动截屏或选文件 | [App Intents](https://developer.apple.com/documentation/appintents/creating-your-first-app-intent)让快捷指令调用 folio 提供的动作。[截屏通知](https://developer.apple.com/documentation/uikit/uiapplication/userdidtakescreenshotnotification)本身不附带图片。 | 沿用[操作按钮与收件箱](shortcuts.md)。先在付款详情页截屏，再把图片传给「存到 folio 收件箱」。[现有动作](../../folio/App/Shortcuts/FolioShortcuts.swift)要求本机验证并打开 folio。默认待核对，自动入账须另行授权并符合已有规则。 |
| 钱包交易、NFC | [交易触发器](https://support.apple.com/zh-cn/guide/shortcuts/apd65c67538a/ios)针对所选钱包卡片的轻触。[NFC 触发器](https://support.apple.com/zh-cn/guide/shortcuts/apde31e9638b/ios)识别事先登记的标签。 | 仅把钱包轻触作为可选提醒。支付宝绑定同一张卡付款、花呗和微信扫码均不能据此确认。 |
| 切出支付 App | [App 触发器](https://support.apple.com/zh-cn/guide/shortcuts/apde31e9638b/ios)在切到其他 App 时也可触发「已关闭」。 | 聊天、取消支付也可能触发。默认关闭，不自动截取切换后的画面，不写账。 |
| 银行扣款短信 | [信息触发器](https://support.apple.com/zh-cn/guide/shortcuts/apdd711f9dff/ios)可由用户按发件人、内容筛选。 | 可试验本地提醒，不收集原文、验证码或完整卡号。收到短信不直接记支出。 |

[个人自动化可自动运行](https://support.apple.com/zh-cn/guide/shortcuts/apd602971e63/ios)，具体动作仍可能需要授权，且受 [App 沙盒](https://support.apple.com/zh-cn/guide/security/sec15bfe098e/web)限制。[FinanceKit](https://developer.apple.com/financekit/)列出的支持地区为美国和英国，另需 Apple 批准及用户授权。没有查到中国大陆银行卡接入依据。

## 后续验证顺序

1. 在 iOS 27 真机用合成通知对照前台、后台、锁屏和隐藏预览，检查实际触发次数、可用字段、是否需要解锁。先验证能否无打扰地送达一个本机候选。
2. 用虚构金额覆盖同一笔支付的两条通知、平台导出和银行流水，以及同一分钟内两笔同额交易。第一组只能入账一次，第二组必须保留两笔或交给用户核对。
3. 对取消、退款、还款、验证码、聊天和缺失金额的样例逐一检查。无有效凭证时不得自动写账。再根据真实设备测试的覆盖率决定是否开放按来源授权。

本次只核对公开资料和现有代码。尚未在 iOS 27 真机上验证通知触发、锁屏执行或各家支付 App 的具体字段，也未连接银行卡或真实支付账户。
