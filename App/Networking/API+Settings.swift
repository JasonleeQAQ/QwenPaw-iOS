import Foundation

struct ModelOption: Identifiable, Hashable, Sendable {
    let slot: ModelSlot
    let name: String
    let providerName: String
    var isLocal = false
    var id: ModelSlot { slot }
}

struct ThinkingInfo: Hashable, Sendable {
    let model: ModelSlot?
    let modelName: String?
    let level: String
    let effective: String
    let options: [String]
    let modelSource: String

    init(_ j: JSONValue) {
        model = ModelSlot(j)
        modelName = j["model_name"]?.string ?? j["model"]?.string
        level = j["value"]?["level"]?.string ?? "inherit"
        effective = j["effective"]?["level"]?.string ?? "inherit"
        modelSource = j["model_source"]?.string ?? ""
        let c = j["control"]
        let efforts = (c?["efforts"]?.array ?? []).compactMap(\.string)
        options = (c?["supports_off"]?.bool ?? false ? ["off"] : []) + efforts
    }

    static func title(_ level: String) -> String {
        switch level {
        case "inherit": "默认"
        case "off": "关闭"
        case "minimal": "极低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "很高"
        case "max": "最高"
        case "budget": "按预算"
        default: level
        }
    }
}

/// 可开关的条目（技能、工具、MCP）。刻意不携带 headers、env、url 等可能含密钥的字段。
struct Toggleable: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case skill, tool, mcp }
    let id: String
    let kind: Kind
    let name: String
    let detail: String
    var enabled: Bool

    init?(_ j: JSONValue, _ kind: Kind) {
        guard let id = (kind == .mcp ? j["key"] : j["name"])?.string else { return nil }
        self.id = id
        self.kind = kind
        name = j["name"]?.string ?? id
        let text = j["description"]?.string ?? ""
        detail = text.isEmpty && kind == .mcp ? (j["transport"]?.string ?? "") : text
        enabled = j["enabled"]?.bool ?? false
    }
}

struct CronJob: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let enabled: Bool
    let schedule: String
    let raw: JSONValue

    init?(_ j: JSONValue) {
        guard let id = j["id"]?.string else { return nil }
        self.id = id
        raw = j
        name = j["name"]?.string ?? id
        enabled = j["enabled"]?.bool ?? true
        let draft = CronDraft(j)
        schedule = draft.summary + " · " + draft.timezone
    }
}

struct TokenUsage: Sendable {
    struct Row: Identifiable, Sendable { let id: String; let input: Int; let output: Int; let calls: Int; var total: Int { input + output } }
    let input: Int
    let output: Int
    let calls: Int
    let cacheHitRate: Double?
    let byModel: [Row]
    let byDate: [Row]

    init(_ j: JSONValue) {
        input = j["total_prompt_tokens"]?.int ?? 0
        output = j["total_completion_tokens"]?.int ?? 0
        calls = j["total_calls"]?.int ?? 0
        cacheHitRate = j["cache_hit_rate"]?.double
        func rows(_ v: JSONValue?) -> [Row] {
            (v?.object ?? [:]).map { key, r in
                Row(id: key, input: r["prompt_tokens"]?.int ?? 0, output: r["completion_tokens"]?.int ?? 0,
                    calls: r["call_count"]?.int ?? 0)
            }
        }
        byModel = rows(j["by_model"]).sorted { $0.total > $1.total }
        byDate = rows(j["by_date"]).sorted { $0.id < $1.id }
    }
}

/// 运行参数。PUT 是整体覆盖，因此始终携带完整原文，只改动指定键。
struct RunningConfig: Sendable, Equatable {
    static let editable: Set<String> = ["max_iters", "shell_command_timeout", "approval_level"]
    let raw: JSONValue

    init?(_ j: JSONValue) {
        guard j.object != nil else { return nil }
        raw = j
    }

    var maxIters: Int { raw["max_iters"]?.int ?? 100 }
    var shellTimeout: Double { raw["shell_command_timeout"]?.double ?? 60 }
    var approvalLevel: ApprovalLevel? { raw["approval_level"]?.string.flatMap { ApprovalLevel(rawValue: $0.uppercased()) } }

    func applying(_ changes: [String: JSONValue]) -> RunningConfig {
        guard case .object(var o) = raw else { return self }
        for (k, v) in changes where Self.editable.contains(k) { o[k] = v }
        return RunningConfig(.object(o)) ?? self
    }

    /// 与另一份配置相比，除 `ignoring` 外有差异的顶层字段。
    func differences(from other: RunningConfig, ignoring: Set<String>) -> [String] {
        let a = raw.object ?? [:], b = other.raw.object ?? [:]
        return Set(a.keys).union(b.keys).subtracting(ignoring).filter { !Self.same(a[$0], b[$0]) }.sorted()
    }

    private static func same(_ a: JSONValue?, _ b: JSONValue?) -> Bool {
        switch (a, b) {
        case (.object(let x)?, .object(let y)?):
            Set(x.keys) == Set(y.keys) && x.allSatisfy { same($0.value, y[$0.key]) }
        case (.array(let x)?, .array(let y)?): x.count == y.count && zip(x, y).allSatisfy { same($0, $1) }
        case (.int?, .double?), (.double?, .int?): a?.double == b?.double // 60 与 60.0 等价
        default: a == b
        }
    }
}

extension APIClient {
    func models() async throws -> [ModelOption] {
        // 必须带 view=selected，全量响应有 1.3 MB。
        let providers = try await send("GET", "/api/models", query: ["view": "selected"]).array ?? []
        var seen = Set<ModelSlot>()
        return providers.filter { $0["enabled"]?.bool ?? true }.flatMap { p -> [ModelOption] in
            guard let pid = p["id"]?.string else { return [] }
            return ((p["models"]?.array ?? []) + (p["extra_models"]?.array ?? [])).compactMap { m in
                guard let id = m["id"]?.string, (m["model_type"]?.string ?? "chat") == "chat" else { return nil }
                let slot = ModelSlot(provider: pid, model: id)
                guard seen.insert(slot).inserted else { return nil }
                return ModelOption(slot: slot, name: m["name"]?.string ?? id, providerName: p["name"]?.string ?? pid,
                                   isLocal: p["is_local"]?.bool ?? false)
            }
        }
    }

    func activeModel() async throws -> ModelSlot? { ModelSlot(try await send("GET", "/api/models/active")["active_llm"]) }

    func setActiveModel(_ slot: ModelSlot, agent: String?) async throws {
        var body: [String: JSONValue] = ["provider_id": .string(slot.provider), "model": .string(slot.model),
                                         "scope": agent == nil ? "global" : "agent"]
        if let agent { body["agent_id"] = .string(agent) }
        try await send("PUT", "/api/models/active", body: .object(body))
    }

    func setChatModel(agent: String, chat: String, _ slot: ModelSlot) async throws {
        try await send("PUT", Self.chatPath(agent, chat, "/model"), body: slot.json)
    }

    func thinking(agent: String, chat: String?, model: ModelSlot?) async throws -> ThinkingInfo {
        if let chat { return ThinkingInfo(try await send("GET", Self.chatPath(agent, chat, "/thinking"))) }
        var q: [String: String] = [:]
        if let model { q = ["provider_id": model.provider, "model": model.model] }
        return ThinkingInfo(try await send("GET", Self.agentPath(agent, "/chats/thinking-default"), query: q))
    }

    func setThinking(agent: String, chat: String, level: String) async throws -> ThinkingInfo {
        ThinkingInfo(try await send("PUT", Self.chatPath(agent, chat, "/thinking"), body: ["level": .string(level)]))
    }

    func runningConfig(agent: String) async throws -> RunningConfig {
        guard let c = RunningConfig(try await send("GET", Self.agentPath(agent, "/workspace/running-config")))
        else { throw APIError.badResponse }
        return c
    }

    /// 读取最新配置 → 只改目标键 → 整体提交 → 重新读取核对。
    func updateRunningConfig(agent: String, changes: [String: JSONValue]) async throws -> RunningConfig {
        let before = try await runningConfig(agent: agent)
        try await send("PUT", Self.agentPath(agent, "/workspace/running-config"), body: before.applying(changes).raw)
        let after = try await runningConfig(agent: agent)
        let wrong = after.differences(from: before.applying(changes), ignoring: [])
        guard wrong.isEmpty else {
            throw APIError.message("已提交，但核对时这些字段与预期不一致：\(wrong.joined(separator: "、"))")
        }
        return after
    }

    func toggles(agent: String, _ kind: Toggleable.Kind) async throws -> [Toggleable] {
        let path = switch kind { case .skill: "/skills"; case .tool: "/tools"; case .mcp: "/mcp" }
        return (try await send("GET", Self.agentPath(agent, path)).array ?? []).compactMap { Toggleable($0, kind) }
    }

    func set(agent: String, _ item: Toggleable, enabled: Bool) async throws {
        let id = PathCoding.segment(item.id)
        switch item.kind {
        case .skill: try await send("POST", Self.agentPath(agent, "/skills/\(id)/\(enabled ? "enable" : "disable")"))
        case .tool, .mcp:
            // 服务端是“翻转”语义：用返回值核对，方向不对就再翻回来。
            let path = Self.agentPath(agent, item.kind == .tool ? "/tools/\(id)/toggle" : "/mcp/toggle/\(id)")
            if try await send("PATCH", path)["enabled"]?.bool == !enabled { try await send("PATCH", path) }
        }
    }

    func cronJobs(agent: String) async throws -> [CronJob] {
        (try await send("GET", Self.agentPath(agent, "/cron/jobs")).array ?? []).compactMap(CronJob.init)
    }

    /// PUT 是整体覆盖：先取最新原文，只写入用户改动的字段。
    func updateCron(agent: String, job: String, from old: CronDraft, to new: CronDraft) async throws {
        let path = Self.agentPath(agent, "/cron/jobs")
        let list = try await send("GET", path).array ?? []
        guard let latest = list.first(where: { $0["id"]?.string == job }) else { throw APIError.message("这个任务已不存在") }
        try await send("PUT", path + "/" + PathCoding.segment(job), body: new.applied(to: latest, original: old))
    }

    func cron(agent: String, job: String, action: String) async throws {
        try await send("POST", Self.agentPath(agent, "/cron/jobs/\(PathCoding.segment(job))/\(action)"))
    }

    func tokenUsage() async throws -> TokenUsage { TokenUsage(try await send("GET", "/api/token-usage")) }
}
