import Foundation

public enum UsageLimitParser {
    /// 判断文本是否包含限额/速率限制关键词
    public static func looksLikeUsageLimitError(_ text: String) -> Bool {
        let lower = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()
        let markers = [
            "usage limit",
            "rate limit",
            "usage_limit_exceeded",
            "5-hour limit",
            "session limit reached",
            "limit reached",
            "hit your limit",
            "quota exceeded",
            "resource_exhausted",
            "使用上限",
            "速率限制",
            "额度已用完"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// 跨平台限额重置时间解析（兼容 Codex、Claude Code、Gemini CLI 中英文与弯引号格式）
    public static func parseResetDate(
        from text: String,
        referenceDate: Date,
        calendar: Calendar = .current
    ) -> Date? {
        let normalized = text
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")

        // 1. 英文完整日期+时间：try again at Dec 1st, 2026 2:42 AM / resets Dec 1, 2026 at 2:42 PM
        if let rawDateTime = firstCapture(
            pattern: #"(?:try again at|resets?(?:\s+at)?)\s+([A-Za-z]{3,9}\s+\d{1,2}(?:st|nd|rd|th)?,?\s+\d{4}\s+(?:at\s+)?\d{1,2}:\d{2}\s*[AP]M)"#,
            in: normalized,
            options: [.caseInsensitive]
        ) {
            let cleaned = rawDateTime
                .replacingOccurrences(of: #"(\d{1,2})(?:st|nd|rd|th)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: #"\s+at\s+"#, with: " ", options: .regularExpression)
            for fmt in ["MMM d yyyy h:mm a", "MMMM d yyyy h:mm a"] {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.timeZone = calendar.timeZone
                df.dateFormat = fmt
                if let parsed = df.date(from: cleaned) {
                    return parsed
                }
            }
        }

        // 2. 英文仅时间（12 小时制）：try again at 7:44 AM / resets 3pm / resets at 3:30 PM
        if let match = firstRegexMatch(
            pattern: #"(?:try again at|resets?(?:\s+at)?)\s+(\d{1,2})(?::(\d{2}))?\s*([AP]M)"#,
            in: normalized,
            options: [.caseInsensitive]
        ), match.count >= 4, let rawHour = Int(match[1]) {
            let minute = Int(match[2]) ?? 0
            let ampm = match[3].uppercased()
            var hour24 = rawHour % 12
            if ampm == "PM" { hour24 += 12 }
            if (0...23).contains(hour24), (0...59).contains(minute) {
                return resolveSameOrNextDay(hour: hour24, minute: minute, referenceDate: referenceDate, calendar: calendar)
            }
        }

        // 3. 英文 24 小时制：resets at 14:30 / try again at 02:42
        if let match = firstRegexMatch(
            pattern: #"(?:try again at|resets?(?:\s+at)?)\s+(\d{1,2}):(\d{2})(?!\s*[AP]M)"#,
            in: normalized,
            options: [.caseInsensitive]
        ), match.count >= 3, let hour = Int(match[1]), let minute = Int(match[2]),
           (0...23).contains(hour), (0...59).contains(minute) {
            return resolveSameOrNextDay(hour: hour, minute: minute, referenceDate: referenceDate, calendar: calendar)
        }

        // 4. 中文 24 小时制：在 02:42后重试 / 将于 07:44 重置
        if let match = firstRegexMatch(
            pattern: #"(?:在|于)\s*(\d{1,2}):(\d{2})\s*(?:后重试|重置)"#,
            in: normalized
        ), match.count >= 3, let hour = Int(match[1]), let minute = Int(match[2]),
           (0...23).contains(hour), (0...59).contains(minute) {
            return resolveSameOrNextDay(hour: hour, minute: minute, referenceDate: referenceDate, calendar: calendar)
        }

        // 5. 相对时长：try again in 2 hours 15 minutes / resets in 45 minutes
        if let relMatch = firstRegexMatch(
            pattern: #"(?:try again in|resets? in)\s+(?:(\d+)\s*days?\s*)?(?:(\d+)\s*hours?\s*)?(?:(\d+)\s*minutes?)?"#,
            in: normalized,
            options: [.caseInsensitive]
        ) {
            let days = relMatch.count > 1 ? (Int(relMatch[1]) ?? 0) : 0
            let hours = relMatch.count > 2 ? (Int(relMatch[2]) ?? 0) : 0
            let mins = relMatch.count > 3 ? (Int(relMatch[3]) ?? 0) : 0
            let totalSec = TimeInterval(days * 86400 + hours * 3600 + mins * 60)
            if totalSec > 0 {
                return referenceDate.addingTimeInterval(totalSec)
            }
        }

        return nil
    }

    private static func resolveSameOrNextDay(
        hour: Int,
        minute: Int,
        referenceDate: Date,
        calendar: Calendar
    ) -> Date? {
        var comps = calendar.dateComponents([.year, .month, .day], from: referenceDate)
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        guard var candidate = calendar.date(from: comps) else { return nil }
        if candidate <= referenceDate.addingTimeInterval(-60) {
            candidate = calendar.date(byAdding: .day, value: 1, to: candidate) ?? candidate
        }
        return candidate
    }

    private static func firstCapture(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let groups = firstRegexMatch(pattern: pattern, in: text, options: options),
              groups.count > 1, !groups[1].isEmpty else {
            return nil
        }
        return groups[1]
    }

    private static func firstRegexMatch(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else {
            return nil
        }
        var results: [String] = []
        for idx in 0..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                results.append(String(text[swiftRange]))
            } else {
                results.append("")
            }
        }
        return results
    }
}
