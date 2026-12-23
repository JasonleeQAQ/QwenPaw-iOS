import Foundation

/// 定时任务的可编辑部分。其余字段（投递目标、运行选项等）始终沿用服务端原文。
struct CronDraft: Hashable, Sendable {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case minutes, hourly, daily, weekly, monthly, once, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .minutes: "每隔几分钟"
            case .hourly: "每小时"
            case .daily: "每天"
            case .weekly: "每周"
            case .monthly: "每月"
            case .once: "指定时间"
            case .custom: "自定义 cron"
            }
        }
    }

    static let intervals = [1, 2, 3, 5, 10, 15, 20, 30]
    static let days = [("mon", "周一"), ("tue", "周二"), ("wed", "周三"), ("thu", "周四"), ("fri", "周五"), ("sat", "周六"), ("sun", "周日")]

    var name: String
    var mode: Mode = .daily
    var interval = 30
    /// 时间都按“任务时区里的钟面时间”保存，用 GMT 表示；改时区时钟面不变。
    var time = Self.wall(hour: 9, minute: 0)
    var weekdays: Set<String> = ["mon"]
    var monthDay = 1
    var runAt = Date.now
    var cron = ""
    var timezone: String
    /// nil 表示内容是无法用纯文本无损表达的结构，只读。
    var content: String?

    init(_ j: JSONValue) {
        name = j["name"]?.string ?? ""
        let s = j["schedule"]
        timezone = s?["timezone"]?.string ?? "UTC"
        content = j["task_type"]?.string == "text" ? (j["text"]?.string ?? "") : Self.plainText(j["request"]?["input"])
        runAt = Self.wall(.now, in: Self.zone(timezone))
        if s?["type"]?.string == "once" {
            mode = .once
            if let t = s?["run_at"]?.string {
                // 不带时区的时间按任务时区理解，即本身就是钟面时间。
                let naive = t.dropFirst(19).allSatisfy { $0 == "." || $0.isNumber }
                if let d = ServerDate.parse(t) { runAt = naive ? d : Self.wall(d, in: Self.zone(timezone)) }
            }
        } else { parse(s?["cron"]?.string ?? "") }
    }

    private mutating func parse(_ text: String) {
        cron = text
        mode = .custom
        let p = text.split(separator: " ").map { String($0).lowercased() }
        guard p.count == 5, p[3] == "*" else { return }
        func number(_ s: String, _ r: ClosedRange<Int>) -> Int? {
            s.allSatisfy { $0.isASCII && $0.isNumber } ? Int(s).flatMap { r.contains($0) ? $0 : nil } : nil
        }
        if p[1] == "*", p[2] == "*", p[4] == "*" {
            if p[0] == "0" { mode = .hourly; return }
            let n = p[0] == "*" ? 1 : p[0].hasPrefix("*/") ? Int(p[0].dropFirst(2)) ?? 0 : 0
            if Self.intervals.contains(n) { interval = n; mode = .minutes }
            return
        }
        guard let m = number(p[0], 0...59), let h = number(p[1], 0...23) else { return }
        if p[2] == "*", p[4] == "*" { mode = .daily }
        else if p[2] == "*", let d = Self.parseDays(p[4]) { weekdays = d; mode = .weekly }
        else if p[4] == "*", let d = number(p[2], 1...31) { monthDay = d; mode = .monthly }
        else { return }
        time = Self.wall(hour: h, minute: m)
    }

    private static func parseDays(_ field: String) -> Set<String>? {
        let names = days.map(\.0)
        func index(_ s: String) -> Int? {
            // crontab 数字：0 和 7 都是周日。
            if let n = Int(s) { return (0...7).contains(n) ? (n + 6) % 7 : nil }
            return names.firstIndex(of: s)
        }
        var out = Set<String>()
        for part in field.split(separator: ",", omittingEmptySubsequences: false) {
            let ends = part.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            guard (1...2).contains(ends.count), let a = index(ends[0]), let b = index(ends[ends.count - 1]), a <= b else { return nil }
            out.formUnion(names[a...b])
        }
        return out
    }

    var expression: String {
        let c = Self.gmt.dateComponents([.hour, .minute], from: time)
        let at = "\(c.minute ?? 0) \(c.hour ?? 9)"
        return switch mode {
        case .minutes: interval == 1 ? "* * * * *" : "*/\(interval) * * * *"
        case .hourly: "0 * * * *"
        case .daily: at + " * * *"
        case .weekly: at + " * * " + Self.days.map(\.0).filter(weekdays.contains).joined(separator: ",")
        case .monthly: at + " \(monthDay) * *"
        case .custom, .once: cron.trimmingCharacters(in: .whitespaces)
        }
    }

    var summary: String {
        let c = Self.gmt.dateComponents([.year, .month, .day, .hour, .minute], from: mode == .once ? runAt : time)
        let clock = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        switch mode {
        case .minutes: return interval == 1 ? "每分钟" : "每 \(interval) 分钟"
        case .hourly: return "每小时"
        case .daily: return "每天 " + clock
        case .weekly: return Self.days.filter { weekdays.contains($0.0) }.map(\.1).joined(separator: "、") + " " + clock
        case .monthly: return "每月 \(monthDay) 日 " + clock
        case .once: return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0) " + clock
        case .custom: return cron
        }
    }

    /// 不能保存的原因；nil 表示可以保存。
    var problem: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "名称不能为空" }
        if let content, content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "内容不能为空" }
        if mode == .weekly, weekdays.isEmpty { return "至少选一天" }
        if mode == .custom, cron.split(separator: " ").count != 5 { return "cron 需要 5 段：分 时 日 月 周" }
        return nil
    }

    func applied(to latest: JSONValue, original: CronDraft) -> JSONValue {
        var j = latest
        if name != original.name { j["name"] = .string(name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let content, content != original.content {
            if j["task_type"]?.string == "text" { j["text"] = .string(content) } else {
                var request = j["request"] ?? .object([:])
                request["input"] = [["role": "user", "content": [["type": "text", "text": .string(content)]]]]
                j["request"] = request
            }
        }
        var s = j["schedule"] ?? .object([:])
        if timezone != original.timezone { s["timezone"] = .string(timezone) }
        if mode == .once {
            if original.mode != .once || runAt != original.runAt || timezone != original.timezone {
                s["type"] = "once"
                s["cron"] = .null
                s["run_at"] = .string(Self.stamp(runAt, in: Self.zone(timezone)))
            }
        } else if original.mode == .once || expression != original.expression {
            s["type"] = "cron"
            s["run_at"] = .null
            s["cron"] = .string(expression)
        }
        j["schedule"] = s
        return j
    }

    /// 只接受能无损还原的单条文字消息，与官方网页端的规则一致。
    private static func plainText(_ input: JSONValue?) -> String? {
        guard let input else { return "" }
        if let s = input.string { return s }
        guard let a = input.array, a.count == 1, let m = a[0].object, Set(m.keys) == ["role", "content"], m["role"] == "user",
              let c = m["content"]?.array, c.count == 1, let b = c[0].object, Set(b.keys) == ["type", "text"], b["type"] == "text"
        else { return nil }
        return b["text"]?.string
    }

    // MARK: 钟面时间

    static let gmtZone = TimeZone(secondsFromGMT: 0)!
    private static var gmt: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = gmtZone; return c }
    static func zone(_ id: String) -> TimeZone { TimeZone(identifier: id) ?? gmtZone }

    static func wall(hour: Int, minute: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(hour * 3600 + minute * 60)) }
    static func wall(_ date: Date, in zone: TimeZone) -> Date { date.addingTimeInterval(Double(zone.secondsFromGMT(for: date))) }

    static func stamp(_ wall: Date, in zone: TimeZone) -> String {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = zone
        let date = local.date(from: gmt.dateComponents([.year, .month, .day, .hour, .minute], from: wall)) ?? wall
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return f.string(from: date)
    }
}
