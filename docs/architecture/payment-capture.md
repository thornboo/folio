# 8G.2 · 国内支付后自动记账的可行性

**建议优先做定期补漏，保留单笔快捷入口。** 目前没有查到让 folio 一次获权后，持续接收支付宝、微信支付和云闪付个人付款成功事件的通用公开接口。漏按一次快捷指令，仍可用[批量对账](imports.md#批量对账与补漏)补齐。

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

1. 优先验证同一笔支付宝绑卡消费的截图、平台账单和银行流水只扣款一次。关联不确定时交给用户核对。
2. 再在 iOS 27 真机用虚构凭证检查操作按钮、锁屏、空白截屏和取消。无有效凭证时不落账。
3. 最后试验用户自选的钱包或短信提醒，核实实际可用字段和误报率，避免每次退出微信都打扰用户。

本次仅做公开资料与代码核对，尚未实测设备、银行卡或真实支付账户。
