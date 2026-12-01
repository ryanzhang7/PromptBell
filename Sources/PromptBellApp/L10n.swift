import Foundation
import SwiftUI
import PromptBellCore

public struct L10n {
    public let isChinese: Bool

    public init(language: AppLanguage) {
        switch language {
        case .zhHans:
            self.isChinese = true
        case .english:
            self.isChinese = false
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            self.isChinese = preferred.lowercased().hasPrefix("zh")
        }
    }

    public func t(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    public func scheduleDisplay(_ kind: ScheduleKind) -> String {
        switch kind {
        case .once(let date):
            let f = DateFormatter()
            f.dateFormat = "MM-dd HH:mm"
            return isChinese ? "单次 · \(f.string(from: date))" : "Once · \(f.string(from: date))"
        case .daily(let h, let m):
            return isChinese
                ? String(format: "每日 · %02d:%02d", h, m)
                : String(format: "Daily · %02d:%02d", h, m)
        case .weekly(let wd, let h, let m):
            let zhDays = ["", "周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            let enDays = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            let idx = (wd >= 1 && wd <= 7) ? wd : 1
            return isChinese
                ? String(format: "每周%@ · %02d:%02d", zhDays[idx], h, m)
                : String(format: "Weekly %@ · %02d:%02d", enDays[idx], h, m)
        }
    }

    public func dispatchOrderDisplay(_ order: DispatchOrder) -> String {
        switch order {
        case .parallel:
            return t("并行发送", "Parallel")
        case .serial(let sec):
            if sec > 0 {
                return t("串行（间隔 \(sec)s）", "Serial (\(sec)s gap)")
            }
            return t("串行发送", "Serial")
        }
    }

    public func deliveryModeDisplay(_ mode: DeliveryMode) -> String {
        switch mode {
        case .queuePreferredWithFallback:
            return t("优先桌面端队列（关闭时自动 CLI 兜底）", "Desktop Queue First (CLI Fallback)")
        case .queueOnly:
            return t("仅桌面端队列", "Desktop Queue Only")
        case .cliResumeOnly:
            return t("仅无界面 CLI 原会话续跑", "Headless CLI Resume Only")
        }
    }

    public func deliveryModeShort(_ mode: DeliveryMode) -> String {
        switch mode {
        case .queuePreferredWithFallback: return t("队列优先", "Queue+")
        case .queueOnly: return t("仅队列", "Queue")
        case .cliResumeOnly: return t("仅 CLI", "CLI")
        }
    }

    public func telemetrySourceLabel(_ source: QuotaTelemetrySource) -> String {
        switch source {
        case .officialTelemetry:
            return t("官方遥测", "Official Telemetry")
        case .limitEventLog:
            return t("限额事件", "Limit Event")
        case .localLogEstimate:
            return t("本地统计", "Local Logs")
        }
    }

    public func countdown(_ date: Date, now: Date) -> String {
        let delta = Int(date.timeIntervalSince(now))
        if delta <= 0 { return t("即将触发", "Due now") }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let mins = (delta % 3600) / 60
        if days > 0 {
            return isChinese ? "\(days)天 \(hours)小时后" : "in \(days)d \(hours)h"
        } else if hours > 0 {
            return isChinese ? "\(hours)小时 \(mins)分钟后" : "in \(hours)h \(mins)m"
        } else if mins > 0 {
            return isChinese ? "\(mins)分钟后" : "in \(mins)m"
        } else {
            return isChinese ? "\(delta)秒后" : "in \(delta)s"
        }
    }

    public func compactCountdown(_ date: Date, now: Date) -> String {
        let delta = Int(date.timeIntervalSince(now))
        if delta <= 0 { return t("现在", "Now") }
        let days = delta / 86400
        let hours = (delta % 86400) / 3600
        let mins = (delta % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        } else if hours > 0 {
            return "\(hours)h \(mins)m"
        } else if mins > 0 {
            return "\(mins)m"
        } else {
            return "\(delta)s"
        }
    }

    public func friendlyDateTime(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let hhmm = DateFormatter()
        hhmm.dateFormat = "HH:mm"
        let timeStr = hhmm.string(from: date)
        if cal.isDate(date, inSameDayAs: now) {
            return isChinese ? "今天 \(timeStr)" : "Today \(timeStr)"
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(date, inSameDayAs: tomorrow) {
            return isChinese ? "明天 \(timeStr)" : "Tomorrow \(timeStr)"
        }
        let full = DateFormatter()
        full.dateFormat = isChinese ? "M月d日 HH:mm" : "MMM d HH:mm"
        return full.string(from: date)
    }

    public func relativePastTime(_ date: Date, now: Date = Date()) -> String {
        let delta = Int(now.timeIntervalSince(date))
        if delta < 60 { return t("刚刚", "just now") }
        let mins = delta / 60
        if mins < 60 { return t("\(mins) 分钟前", "\(mins)m ago") }
        let hours = mins / 60
        if hours < 24 { return t("\(hours) 小时前", "\(hours)h ago") }
        let days = hours / 24
        return t("\(days) 天前", "\(days)d ago")
    }
}

public extension ProviderID {
    var brandColor: Color {
        switch self {
        case .codex:
            return Color(red: 0.06, green: 0.64, blue: 0.50)
        case .claudeCode:
            return Color(red: 0.85, green: 0.45, blue: 0.30)
        case .geminiCLI:
            return Color(red: 0.25, green: 0.52, blue: 0.96)
        case .customCommand:
            return Color(red: 0.48, green: 0.45, blue: 0.68)
        }
    }
}
