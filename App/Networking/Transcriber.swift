import Foundation

/// 语音转文字。默认由 QwenPaw 服务器转写；在本机填了硅基流动的 Key 时直接调用硅基流动。
enum Transcriber {
    struct Model: Identifiable, Hashable { let id: String; let note: String }
    static let models = [
        Model(id: "FunAudioLLM/SenseVoiceSmall", note: "免费"),
        Model(id: "TeleAI/TeleSpeechASR", note: "价格以官网为准"),
        Model(id: "Qwen/Qwen3-ASR-1.7B", note: "按时长计费，官方接口文档未列出，可能不可用"),
    ]

    static let host = URL(string: "https://api.siliconflow.cn")!
    private static var endpoint: URL {
        #if DEBUG
        if let mock = UserDefaults.standard.string(forKey: "asrBase"), let url = URL(string: mock) { return url.appending(path: "v1/audio/transcriptions") }
        #endif
        return host.appending(path: "v1/audio/transcriptions")
    }

    // Key 和登录 Token 一样只存钥匙串。
    static var key: String? { TokenStore.load(for: host) }
    static func setKey(_ key: String) -> Bool { TokenStore.save(key, for: host) }
    static func clearKey() { TokenStore.delete(for: host) }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        return URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    /// 返回 Content-Type 和请求体。
    static func form(_ wav: Data, model: String? = nil) -> (type: String, body: Data) {
        let boundary = "qwenpaw-" + UUID().uuidString
        var body = Data()
        if let model { body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n".utf8)) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return ("multipart/form-data; boundary=\(boundary)", body)
    }

    static func transcribe(_ wav: Data, model: String, key: String) async throws -> String {
        let (type, body) = form(wav, model: model)
        var r = URLRequest(url: endpoint, timeoutInterval: 90)
        r.httpMethod = "POST"
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue(type, forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        do {
            let (data, response) = try await session.data(for: r)
            return try parse(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let e as URLError { throw APIError.network(e.code) }
    }

    static func parse(_ data: Data, status: Int) throws -> String {
        let json = try? JSONValue.parse(data)
        guard status == 200 else {
            let detail = json?["message"]?.string ?? json?.string
            let why = switch status {
            case 401: "硅基流动的 API Key 无效，请在“设置 → 语音输入”里检查"
            case 429: "转写请求过于频繁，请稍后重试"
            default: "转写失败（\(status)）" + (detail.map { "：" + $0.prefix(120) } ?? "")
            }
            throw APIError.message(why)
        }
        return try text(from: data)
    }

    static func text(from data: Data) throws -> String {
        guard let raw = (try? JSONValue.parse(data))?["text"]?.string else { throw APIError.badResponse }
        let text = clean(raw)
        if text.isEmpty { throw APIError.message("没有识别到说话内容") }
        return text
    }

    /// SenseVoice 会在文字里附带情绪、背景音等标签和表情，语音输入不需要。
    static func clean(_ raw: String) -> String {
        let s = raw.replacing(/<\|[^|>]*\|>/, with: "")
        return String(s.filter { c in !c.unicodeScalars.contains { $0.properties.isEmojiPresentation } })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 接在已有文字后面；只有两边都是英文或数字时才补空格。
    static func append(_ text: String, to draft: String) -> String {
        guard let l = draft.last, let f = text.first else { return draft + text }
        let word: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return draft + (word(f) && (word(l) || ".,!?;:".contains(l)) ? " " : "") + text
    }
}
