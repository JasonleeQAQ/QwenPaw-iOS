import Foundation

struct PendingApproval: Identifiable, Hashable, Sendable {
    let id: String
    let sessionID: String
    let rootSessionID: String
    let agentID: String
    let toolName: String
    let severity: String
    let summary: String
    let params: String
    let similarTarget: String?
    let exactTarget: String?
    let expiresAt: Date?

    init?(_ j: JSONValue) {
        guard let id = j["request_id"]?.string else { return nil }
        self.id = id
        sessionID = j["session_id"]?.string ?? ""
        let root = j["root_session_id"]?.string ?? ""
        rootSessionID = root.isEmpty ? sessionID : root
        agentID = j["owner_agent_id"]?.string ?? j["agent_id"]?.string ?? ""
        toolName = j["tool_display_name"]?.string ?? j["tool_name"]?.string ?? "未知工具"
        severity = j["severity"]?.string ?? ""
        summary = j["findings_summary"]?.string ?? ""
        params = ChatItemBuilder.clip(j["tool_params"]?.displayText ?? "")
        exactTarget = j["exact_target"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        similarTarget = (j["is_generalized"]?.bool ?? false) ? j["similar_target"]?.string : nil
        if let created = j["created_at"]?.double ?? ServerDate.parse(j["created_at"]?.string)?.timeIntervalSince1970,
           let timeout = j["timeout_seconds"]?.double, timeout > 0 {
            expiresAt = Date(timeIntervalSince1970: created + timeout)
        } else { expiresAt = nil }
    }
}

enum ApprovalScope: String, Sendable { case once, exact, similar }

struct SessionRef: Hashable, Sendable {
    var sessionID: String
    var userID: String
    var channel: String
    init(_ chat: Chat) { sessionID = chat.sessionID; userID = chat.userID; channel = chat.channel }
}

extension APIClient {
    static func chatBody(_ ref: SessionRef, text: String, attachments: [Attachment], clientID: String,
                         approval: ApprovalLevel?) -> JSONValue {
        var content: [JSONValue] = attachments.map { a in
            switch a.kind {
            case .image: ["type": "image", "image_url": .string(a.url)]
            case .video: ["type": "video", "video_url": .string(a.url)]
            case .audio: ["type": "audio", "data": .string(a.url)]
            case .file: ["type": "file", "file_url": .string(a.url), "file_name": .string(a.name)]
            }
        }
        if !text.isEmpty { content.insert(["type": "text", "text": .string(text)], at: 0) }
        var body: [String: JSONValue] = [
            "input": [["role": "user", "type": "message", "content": .array(content),
                       "metadata": ["qwenpaw_client_message_id": .string(clientID)]]],
            "session_id": .string(ref.sessionID), "user_id": .string(ref.userID), "channel": .string(ref.channel),
            "stream": true,
        ]
        if let approval { body["request_context"] = ["approval_level": .string(approval.rawValue)] }
        return .object(body)
    }

    func startTurn(agent: String, body: JSONValue) async throws -> URLSession.AsyncBytes {
        try await openStream(Self.agentPath(agent, "/console/chat"), body: body)
    }

    /// 接回正在运行的任务。请求体不含任何用户消息，不会触发新任务。
    func reattach(agent: String, _ ref: SessionRef) async throws -> URLSession.AsyncBytes {
        try await openStream(Self.agentPath(agent, "/console/chat"), query: ["materialized_replay": "1"], body: [
            "reconnect": true, "session_id": .string(ref.sessionID), "user_id": .string(ref.userID),
            "channel": .string(ref.channel),
        ])
    }

    func stop(agent: String, chat: String) async throws {
        try await send("POST", Self.agentPath(agent, "/console/chat/stop"), query: ["chat_id": chat])
    }

    func pendingApprovals() async throws -> [PendingApproval] {
        // 不能带 session_id，否则会消费掉推送消息。
        (try await send("GET", "/api/console/push-messages", timeout: 15)["pending_approvals"]?.array ?? [])
            .compactMap(PendingApproval.init)
    }

    func resolve(_ a: PendingApproval, approve: Bool, scope: ApprovalScope) async throws {
        try await send("POST", approve ? "/api/approval/approve" : "/api/approval/deny", body: [
            "request_id": .string(a.id), "session_id": .string(a.rootSessionID), "scope": .string(scope.rawValue),
        ])
    }

    func upload(agent: String, data: Data, fileName: String, mimeType: String) async throws -> String {
        let boundary = "qwenpaw-" + UUID().uuidString
        let safe = fileName.replacingOccurrences(of: "\"", with: "_").components(separatedBy: .newlines).joined()
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safe)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var r = try makeRequest("POST", Self.agentPath(agent, "/console/upload"), timeout: 300)
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        guard let url = try JSONValue.parse(try await perform(r))["url"]?.string else { throw APIError.badResponse }
        return url
    }

    /// 服务器是否开启了语音转写。旧版本没有这个接口，按未开启处理。
    func transcriptionEnabled() async throws -> Bool {
        do {
            let type = try await send("GET", "/api/workspace/transcription-provider-type", timeout: 10)["transcription_provider_type"]?.string
            return type != nil && type != "disabled"
        } catch APIError.notFound { return false }
    }

    /// 由服务器调用它配置的转写服务，密钥不经过手机。
    func transcribe(_ wav: Data) async throws -> String {
        let (type, body) = Transcriber.form(wav)
        var r = try makeRequest("POST", "/api/workspace/transcribe", timeout: 90)
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        do { return try Transcriber.text(from: try await perform(r)) } catch APIError.http(let code, _) where code == 400 || code == 500 {
            throw APIError.message(code == 400 ? "服务器没有开启语音转写" : "没有识别到说话内容，或服务器的转写服务出错")
        }
    }

    func file(_ previewPath: String) async throws -> Data {
        try await perform(try makeRequest("GET", previewPath, timeout: 120))
    }
}
