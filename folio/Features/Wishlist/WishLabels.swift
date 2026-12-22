import SwiftUI

extension WishPriority {
    var title: String {
        switch self {
        case .high: "高"
        case .normal: "普通"
        case .low: "低"
        }
    }
}

extension Wish {
    func label(hidden: Bool) -> String {
        switch status {
        case .watching: "已收藏"
        case .saving: !hidden && funded ? "已攒够" : "攒钱中"
        case .paused: "已暂停"
        case .achieved: "已实现"
        case .cancelled: "已放弃"
        }
    }

    var progressFraction: Double {
        guard draft.targetFen > 0 else { return 0 }
        return Double(reservedFen) / Double(draft.targetFen)
    }

    var progressTint: Color {
        if status == .paused { return FolioTheme.secondaryText }
        return funded ? FolioTheme.positive : FolioTheme.accent
    }

    var gapLabel: String {
        funded ? "已攒够" : "还差 \(Yuan.format(remainingFen))"
    }
}

extension WishError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidName: "请输入心愿名称，最多 80 个字。"
        case .invalidAmount: "请填写大于零的金额，最多两位小数。"
        case .invalidDate: "请检查目标日期和冷静期。"
        case .invalidLink: "请输入以 https:// 或 http:// 开头的网页链接，不要包含账号或密码。"
        case .longNote: "备注最多 500 个字。"
        case .stale: "心愿已变化，请重新打开核对。"
        case .closed: "当前状态不支持这项操作，请先核对心愿。"
        case .paused: "请先继续攒钱，再增加预留。"
        case .overTarget: "预留不能超过目标金额。调低目标前，可以先释放部分预留。"
        case .overReserved: "释放金额不能超过已经攒下的钱。"
        case .insufficientRoom: "可安排的金额不足，请先核对待付、生活费和其他预留。"
        case .noProjection: "暂时无法计算可用金额，请先核对账户和资金计划。"
        case .cooling: "冷静期尚未结束，可以稍后再来，或在编辑中关闭冷静期。"
        case .invalidPurchase: "请选择一笔金额相符、未关联、未撤销且没有退款的有效支出。"
        case .linked: "这笔支出已经关联了其他计划，请先核对。"
        case .allocationChanged: "资金或心愿已经变化，本次没有调整预留。请返回重新查看建议。"
        case .repaymentUsed: "部分心愿预留已用于还款。请先核对对应账单，无法直接恢复这笔预留。"
        }
    }
}
